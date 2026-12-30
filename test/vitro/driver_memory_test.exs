defmodule Vitro.DriverMemoryTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Memory
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  setup do
    {:ok, driver} = start_supervised(Memory)
    {:ok, driver: driver}
  end

  defp apply_ops(driver, ops) do
    {:ok, iodata} = Protocol.encode_batch(ops)
    Memory.apply_batch(driver, iodata)
  end

  describe "basic lifecycle and inspection helpers" do
    test "creates, updates, frames, builds tree, commits, and resets", %{driver: driver} do
      assert Memory.node_count(driver) == 0
      assert Memory.batch_history(driver) == []
      assert :error = Memory.get_node(driver, 1)

      ops = [
        {:create_node, 1, :window},
        {:create_node, 2, :view},
        {:create_node, 3, :text},
        {:update_props, 1, %{title: "Main", width: 800}},
        {:update_props, 3, %{content: "Hello"}},
        {:set_frame, 2, 10, 20, 100, 50},
        {:insert_child, 1, 2, 0},
        {:insert_child, 2, 3, 0},
        {:commit_batch, 1},
        {:commit_batch, 2}
      ]

      assert :ok = apply_ops(driver, ops)
      assert Memory.node_count(driver) == 3
      assert Memory.batch_history(driver) == [1, 2]

      assert {:ok, win} = Memory.get_node(driver, 1)
      assert win.id == 1
      assert win.primitive == :window
      assert win.props == %{title: "Main", width: 800}
      assert win.frame == {0.0, 0.0, 0.0, 0.0}
      assert win.parent == nil
      assert win.children == [2]

      assert {:ok, view} = Memory.get_node(driver, 2)
      assert view.parent == 1
      assert view.children == [3]
      assert view.frame == {10.0, 20.0, 100.0, 50.0}

      assert {:ok, text} = Memory.get_node(driver, 3)
      assert text.parent == 2
      assert text.children == []
      assert text.props == %{content: "Hello"}

      snap = Memory.snapshot(driver)
      assert map_size(snap.nodes) == 3
      assert snap.batch_history == [1, 2]

      assert :ok = Memory.reset(driver)
      assert Memory.node_count(driver) == 0
      assert Memory.batch_history(driver) == []
      assert Memory.snapshot(driver) == %{nodes: %{}, batch_history: []}
    end
  end

  describe "atomic batch rollback and invariants" do
    test "rolls back entire batch if any mid-batch operation fails", %{driver: driver} do
      assert :ok =
               apply_ops(driver, [
                 {:create_node, 1, :window},
                 {:create_node, 2, :view},
                 {:insert_child, 1, 2, 0},
                 {:commit_batch, 1}
               ])

      before_snap = Memory.snapshot(driver)

      # Valid ops followed by an error (unknown node 999) followed by commit
      bad_ops = [
        {:create_node, 3, :text},
        {:update_props, 2, %{visible: false}},
        {:set_frame, 2, 5.0, 5.0, 50.0, 50.0},
        {:insert_child, 2, 3, 0},
        {:update_props, 999, %{title: "Boom"}},
        {:commit_batch, 2}
      ]

      assert {:error, {:unknown_node, 999}} = apply_ops(driver, bad_ops)
      assert Memory.snapshot(driver) == before_snap
    end

    test "rejects invalid protocol binary without altering state", %{driver: driver} do
      assert :ok = apply_ops(driver, [{:create_node, 1, :window}, {:commit_batch, 1}])
      before_snap = Memory.snapshot(driver)

      assert {:error, _} = Memory.apply_batch(driver, <<"BAD", 1::8, 0::32>>)
      assert Memory.snapshot(driver) == before_snap
    end

    test "rejects duplicate node_id", %{driver: driver} do
      assert :ok = apply_ops(driver, [{:create_node, 1, :window}])
      assert {:error, {:duplicate_node, 1}} = apply_ops(driver, [{:create_node, 1, :view}])

      # Even within the same batch
      assert {:error, {:duplicate_node, 2}} =
               apply_ops(driver, [{:create_node, 2, :view}, {:create_node, 2, :text}])

      assert Memory.node_count(driver) == 1
    end

    test "rejects unknown node_id across operations", %{driver: driver} do
      assert :ok = apply_ops(driver, [{:create_node, 1, :view}])

      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:update_props, 99, %{}}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:set_frame, 99, 0, 0, 10, 10}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:destroy_node, 99}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:insert_child, 99, 1, 0}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:insert_child, 1, 99, 0}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:remove_node, 99, 1}])
      assert {:error, {:unknown_node, 99}} = apply_ops(driver, [{:remove_node, 1, 99}])
    end

    test "detects self-parent and multi-level ancestor cycles", %{driver: driver} do
      assert :ok =
               apply_ops(driver, [
                 {:create_node, 1, :view},
                 {:create_node, 2, :view},
                 {:create_node, 3, :view},
                 {:create_node, 4, :view},
                 {:insert_child, 1, 2, 0},
                 {:insert_child, 2, 3, 0},
                 {:insert_child, 3, 4, 0}
               ])

      assert {:error, {:cycle_detected, 1, 1}} = apply_ops(driver, [{:insert_child, 1, 1, 0}])
      assert {:error, {:cycle_detected, 2, 1}} = apply_ops(driver, [{:insert_child, 2, 1, 0}])
      assert {:error, {:cycle_detected, 4, 1}} = apply_ops(driver, [{:insert_child, 4, 1, 0}])
    end

    test "reparents children cleanly and clamps insertion index", %{driver: driver} do
      assert :ok =
               apply_ops(driver, [
                 {:create_node, 1, :view},
                 {:create_node, 2, :view},
                 {:create_node, 3, :text},
                 {:create_node, 4, :text},
                 {:create_node, 5, :text},
                 # Insert at huge index -> clamps to end
                 {:insert_child, 1, 3, 999},
                 {:insert_child, 1, 4, 999},
                 {:insert_child, 1, 5, 1}
               ])

      assert {:ok, p1} = Memory.get_node(driver, 1)
      assert p1.children == [3, 5, 4]

      # Reparent node 5 from parent 1 to parent 2
      assert :ok = apply_ops(driver, [{:insert_child, 2, 5, 0}])

      assert {:ok, p1_after} = Memory.get_node(driver, 1)
      assert {:ok, p2_after} = Memory.get_node(driver, 2)
      assert {:ok, c5_after} = Memory.get_node(driver, 5)
      assert p1_after.children == [3, 4]
      assert p2_after.children == [5]
      assert c5_after.parent == 2

      # Reorder node 3 within the same parent (1) from index 0 to end
      assert :ok = apply_ops(driver, [{:insert_child, 1, 3, 10}])
      assert {:ok, p1_reordered} = Memory.get_node(driver, 1)
      assert p1_reordered.children == [4, 3]
    end

    test "remove_node errors if not a child and detaches valid child without destroying", %{
      driver: driver
    } do
      assert :ok =
               apply_ops(driver, [
                 {:create_node, 1, :view},
                 {:create_node, 2, :view},
                 {:create_node, 3, :text},
                 {:insert_child, 1, 3, 0}
               ])

      assert {:error, {:not_a_child, 2, 3}} = apply_ops(driver, [{:remove_node, 2, 3}])

      assert :ok = apply_ops(driver, [{:remove_node, 1, 3}])
      assert {:ok, p1} = Memory.get_node(driver, 1)
      assert {:ok, c3} = Memory.get_node(driver, 3)
      assert p1.children == []
      assert c3.parent == nil
      assert Memory.node_count(driver) == 3
    end

    test "destroy_node detaches from parent and recursively destroys subtree", %{driver: driver} do
      assert :ok =
               apply_ops(driver, [
                 {:create_node, 1, :window},
                 {:create_node, 2, :view},
                 {:create_node, 3, :view},
                 {:create_node, 4, :text},
                 {:create_node, 5, :text},
                 {:insert_child, 1, 2, 0},
                 {:insert_child, 2, 3, 0},
                 {:insert_child, 3, 4, 0},
                 {:insert_child, 1, 5, 1}
               ])

      assert :ok = apply_ops(driver, [{:destroy_node, 2}])
      assert Memory.node_count(driver) == 2
      assert {:ok, win} = Memory.get_node(driver, 1)
      assert win.children == [5]
      assert :error = Memory.get_node(driver, 2)
      assert :error = Memory.get_node(driver, 3)
      assert :error = Memory.get_node(driver, 4)
      assert {:ok, _} = Memory.get_node(driver, 5)
    end
  end

  describe "events and subscriber lifecycle" do
    test "simulates struct and binary events and supports unsubscribe", %{driver: driver} do
      assert :ok = Memory.subscribe(driver, self())

      struct_ev = %Event{
        type: :pointer_down,
        node_id: 1,
        data: %{x: 10.0, y: 20.0, button: 1, modifiers: 0}
      }

      assert :ok = Memory.simulate_event(driver, struct_ev)
      assert_receive {:vitro_event, ^struct_ev}

      bin_ev = Event.encode!(%Event{type: :window_close, node_id: 1, data: %{}})
      assert :ok = Memory.simulate_event(driver, bin_ev)
      assert_receive {:vitro_event, %Event{type: :window_close, node_id: 1, data: %{}}}

      # Malformed binary and invalid event terms return error cleanly
      assert {:error, _} = Memory.simulate_event(driver, <<0xFF, 1::32>>)

      assert {:error, {:invalid_event, :not_an_event}} =
               Memory.simulate_event(driver, :not_an_event)

      assert {:error, :invalid_iodata} = Memory.apply_batch(driver, [:not_valid_iodata])

      # reset/1 preserves active subscribers
      assert :ok = Memory.reset(driver)
      assert :ok = Memory.simulate_event(driver, struct_ev)
      assert_receive {:vitro_event, ^struct_ev}

      assert :ok = Memory.unsubscribe(driver, self())
      assert :ok = Memory.simulate_event(driver, struct_ev)
      refute_receive {:vitro_event, _}
    end

    test "auto-cleans up dead subscriber via :DOWN monitor", %{driver: driver} do
      parent = self()

      sub =
        spawn(fn ->
          send(parent, {:sub_pid, self()})

          receive do
            :exit_now -> :ok
          end
        end)

      assert_receive {:sub_pid, ^sub}
      assert :ok = Memory.subscribe(driver, sub)
      assert :ok = Memory.subscribe(driver, self())

      ref = Process.monitor(sub)
      send(sub, :exit_now)
      assert_receive {:DOWN, ^ref, :process, ^sub, :normal}

      # Allow driver to process its own :DOWN message and ensure broadcast still works cleanly
      ev = %Event{type: :window_close, node_id: 1, data: %{}}
      assert :ok = Memory.simulate_event(driver, ev)
      assert_receive {:vitro_event, ^ev}
    end
  end

  describe "measure_text integration" do
    test "measures directly without cache and via :text_cache when configured" do
      {:ok, direct_driver} = start_supervised({Memory, []}, id: :direct_driver)
      queries = [Query.new(text: "Hello"), Query.new(text: "World!")]

      assert {:ok, [%Result{}, %Result{}]} = Memory.measure_text(direct_driver, queries)

      cache_name = :"driver_test_cache_#{System.unique_integer([:positive])}"
      {:ok, _cache} = start_supervised({Cache, name: cache_name})

      {:ok, cached_driver} =
        start_supervised({Memory, text_cache: cache_name}, id: :cached_driver)

      assert {:ok, results1} = Memory.measure_text(cached_driver, queries)
      assert %{misses: 2, hits: 0} = Cache.stats(cache_name)

      assert {:ok, results2} = Memory.measure_text(cached_driver, queries)
      assert results1 == results2
      assert %{misses: 2, hits: 2} = Cache.stats(cache_name)
    end
  end
end
