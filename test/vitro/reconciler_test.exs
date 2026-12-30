defmodule Vitro.ReconcilerTest do
  use ExUnit.Case, async: true

  alias Vitro.Node
  alias Vitro.Reconciler
  alias Vitro.Reconciler.State

  describe "initial mount and batch seq" do
    test "mounts tree, assigns IDs, emits minimal create/update/insert ops, and marks all dirty" do
      state = Reconciler.new()
      assert %State{next_id: 1, root_id: nil, nodes: %{}, event_map: %{}, batch_seq: 0} = state

      tree =
        Node.window([title: "Win", width: 800, height: 600, on_close: :quit], [
          Node.view([padding: 10, background_color: {:rgba, 0, 0, 0, 255}], [
            Node.text("Hi", on_click: :text_tap)
          ])
        ])

      {state1, ops, dirty, event_map} = Reconciler.reconcile(state, tree)

      assert state1.root_id == 1
      assert map_size(state1.nodes) == 3
      assert MapSet.new([1, 2, 3]) == dirty
      assert event_map[1] == %{on_close: :quit}
      assert event_map[3] == %{on_click: :text_tap}
      assert state1.event_map == event_map

      assert {:create_node, 1, :window} in ops
      assert {:create_node, 2, :view} in ops
      assert {:create_node, 3, :text} in ops
      assert {:insert_child, 1, 2, 0} in ops
      assert {:insert_child, 2, 3, 0} in ops
      assert {:update_props, 1, %{title: "Win"}} in ops
      assert {:update_props, 3, %{content: "Hi"}} in ops

      {b1, state2} = Reconciler.next_batch_id(state1)
      {b2, state3} = Reconciler.next_batch_id(state2)
      assert b1 == 1
      assert b2 == 2
      assert state3.batch_seq == 2
    end
  end

  describe "minimal diffing and dirty layout tracking" do
    test "identical tree emits 0 ops and 0 dirty layout IDs" do
      tree = Node.window([title: "App"], [Node.text("Static")])
      {state, _ops, _dirty, _events} = Reconciler.reconcile(Reconciler.new(), tree)

      {state2, ops2, dirty2, _events2} = Reconciler.reconcile(state, tree)
      assert ops2 == []
      assert MapSet.size(dirty2) == 0
      assert state2.nodes == state.nodes
    end

    test "visual-only change emits update_props without marking layout dirty" do
      t1 =
        Node.window([title: "App"], [
          Node.view([background_color: {:rgba, 10, 10, 10, 255}, opacity: 1.0], [
            Node.text("Hello", color: {:rgba, 0, 0, 0, 255})
          ])
        ])

      {s1, _ops, _dirty, _} = Reconciler.reconcile(Reconciler.new(), t1)

      t2 =
        Node.window([title: "App"], [
          Node.view([background_color: {:rgba, 200, 10, 10, 255}, opacity: 0.5], [
            Node.text("Hello", color: {:rgba, 255, 255, 255, 255})
          ])
        ])

      {_s2, ops2, dirty2, _} = Reconciler.reconcile(s1, t2)

      assert MapSet.size(dirty2) == 0

      assert {:update_props, 2, %{background_color: {:rgba, 200, 10, 10, 255}, opacity: 0.5}} in ops2

      assert {:update_props, 3, %{color: {:rgba, 255, 255, 255, 255}}} in ops2
      assert length(ops2) == 2
    end

    test "event-only change emits 0 protocol ops and 0 dirty layout IDs while updating event_map" do
      t1 = Node.window([], [Node.view([on_click: :first], [])])
      {s1, _, _, ev1} = Reconciler.reconcile(Reconciler.new(), t1)
      assert ev1[2] == %{on_click: :first}

      t2 = Node.window([], [Node.view([on_click: :second, on_focus: :focused], [])])
      {s2, ops2, dirty2, ev2} = Reconciler.reconcile(s1, t2)

      assert ops2 == []
      assert MapSet.size(dirty2) == 0
      assert ev2[2] == %{on_click: :second, on_focus: :focused}
      assert s2.event_map == ev2
    end

    test "layout change or :text intrinsic prop change marks node dirty" do
      t1 =
        Node.window([], [
          Node.view([width: 100], [
            Node.text("One", font_size: 14.0)
          ])
        ])

      {s1, _, _, _} = Reconciler.reconcile(Reconciler.new(), t1)

      # Changing :text content marks text node dirty
      t2 =
        Node.window([], [
          Node.view([width: 100], [
            Node.text("One two three", font_size: 14.0)
          ])
        ])

      {s2, ops2, dirty2, _} = Reconciler.reconcile(s1, t2)
      assert MapSet.member?(dirty2, 3)
      refute MapSet.member?(dirty2, 2)
      assert {:update_props, 3, %{content: "One two three"}} in ops2

      # Changing font_size marks text node dirty
      t3 =
        Node.window([], [
          Node.view([width: 100], [
            Node.text("One two three", font_size: 20.0)
          ])
        ])

      {s3, _ops3, dirty3, _} = Reconciler.reconcile(s2, t3)
      assert MapSet.member?(dirty3, 3)

      # Changing view layout prop marks view dirty with 0 visual ops
      t4 =
        Node.window([], [
          Node.view([width: 250], [
            Node.text("One two three", font_size: 20.0)
          ])
        ])

      {_s4, ops4, dirty4, _} = Reconciler.reconcile(s3, t4)
      assert ops4 == []
      assert MapSet.member?(dirty4, 2)
    end
  end

  describe "memoized subtree skip" do
    test "skips entire subtree in O(1) when non-nil memo and type match" do
      # Initial mount with memo: :v1 and content "Initial"
      t1 =
        Node.window([], [
          Node.view([memo: {:list, 1}], [
            Node.text("Initial"),
            Node.text("Second")
          ])
        ])

      {s1, _, _, _} = Reconciler.reconcile(Reconciler.new(), t1)

      # Even if children differ inside the memoized node, matching non-nil memo skips diffing!
      t2 =
        Node.window([], [
          Node.view([memo: {:list, 1}], [
            Node.text("Changed inside but memo matches!")
          ])
        ])

      {s2, ops2, dirty2, _} = Reconciler.reconcile(s1, t2)
      assert ops2 == []
      assert MapSet.size(dirty2) == 0
      assert s2.nodes == s1.nodes

      # Changing memo value triggers normal diffing
      t3 =
        Node.window([], [
          Node.view([memo: {:list, 2}], [
            Node.text("Updated")
          ])
        ])

      {s3, ops3, dirty3, _} = Reconciler.reconcile(s2, t3)
      assert ops3 != []
      assert MapSet.size(dirty3) > 0
      assert map_size(s3.nodes) == 3
    end
  end

  describe "keyed and unkeyed child diffing and recursive cleanup" do
    test "reorders, inserts, and deletes keyed children preserving existing node IDs" do
      t1 =
        Node.window([], [
          Node.text("A", key: :a, on_click: :click_a),
          Node.text("B", key: :b, on_click: :click_b),
          Node.text("C", key: :c, on_click: :click_c)
        ])

      {s1, _, _, _} = Reconciler.reconcile(Reconciler.new(), t1)
      # IDs: 1=window, 2=:a, 3=:b, 4=:c
      assert s1.nodes[1].children_ids == [2, 3, 4]

      # Reorder to [:c, :a], remove :b, insert :d
      t2 =
        Node.window([], [
          Node.text("C", key: :c, on_click: :click_c),
          Node.text("D", key: :d, on_click: :click_d),
          Node.text("A", key: :a, on_click: :click_a)
        ])

      {s2, ops2, dirty2, ev2} = Reconciler.reconcile(s1, t2)

      # :c (4) and :a (2) must retain their original IDs; :b (3) destroyed; :d (5) created
      assert s2.nodes[1].children_ids == [4, 5, 2]
      refute Map.has_key?(s2.nodes, 3)
      refute Map.has_key?(ev2, 3)
      assert ev2[5] == %{on_click: :click_d}
      assert {:remove_node, 1, 3} in ops2
      assert {:destroy_node, 3} in ops2
      assert {:create_node, 5, :text} in ops2
      assert MapSet.member?(dirty2, 1)
      assert MapSet.member?(dirty2, 5)
    end

    test "replaces unkeyed child when type changes and recursively cleans up subtree" do
      t1 =
        Node.window([], [
          Node.view([on_click: :v], [
            Node.view([on_click: :nested], [
              Node.text("Deep", on_click: :deep)
            ])
          ])
        ])

      {s1, _, _, _} = Reconciler.reconcile(Reconciler.new(), t1)
      assert map_size(s1.nodes) == 4
      assert map_size(s1.event_map) == 3

      # Replace child at index 0 (:view) with :text
      t2 =
        Node.window([], [
          Node.text("Replaced", on_click: :new_leaf)
        ])

      {s2, ops2, dirty2, ev2} = Reconciler.reconcile(s1, t2)
      assert map_size(s2.nodes) == 2
      assert {:destroy_node, 2} in ops2
      refute Map.has_key?(s2.nodes, 2)
      refute Map.has_key?(s2.nodes, 3)
      refute Map.has_key?(s2.nodes, 4)
      refute Map.has_key?(ev2, 2)
      refute Map.has_key?(ev2, 3)
      refute Map.has_key?(ev2, 4)
      assert ev2[5] == %{on_click: :new_leaf}
      assert MapSet.member?(dirty2, 1)
      assert MapSet.member?(dirty2, 5)
    end

    test "keyed reorder LIS ops execute cleanly on Vitro.Driver.Memory and preserve exact order" do
      {:ok, driver} = start_supervised(Vitro.Driver.Memory)

      make_tree = fn keys ->
        Node.window([], Enum.map(keys, &Node.text("item #{&1}", key: &1)))
      end

      s0 = Reconciler.new()
      {s1, ops1, _, _} = Reconciler.reconcile(s0, make_tree.([:a, :b, :c, :d, :e]))
      {b1, s1} = Reconciler.next_batch_id(s1)

      :ok =
        Vitro.Driver.Memory.apply_batch(
          driver,
          Vitro.Protocol.encode_batch!(ops1 ++ [{:commit_batch, b1}])
        )

      # Complex shuffle + delete :c + insert :f
      {s2, ops2, _, _} = Reconciler.reconcile(s1, make_tree.([:e, :b, :f, :d, :a]))
      {b2, _s2} = Reconciler.next_batch_id(s2)

      :ok =
        Vitro.Driver.Memory.apply_batch(
          driver,
          Vitro.Protocol.encode_batch!(ops2 ++ [{:commit_batch, b2}])
        )

      {:ok, win} = Vitro.Driver.Memory.get_node(driver, 1)

      labels =
        Enum.map(win.children, fn id ->
          {:ok, n} = Vitro.Driver.Memory.get_node(driver, id)
          n.props.content
        end)

      assert labels == ["item e", "item b", "item f", "item d", "item a"]
    end
  end
end
