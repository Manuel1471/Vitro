defmodule Vitro.LayoutTest do
  use ExUnit.Case, async: true

  alias Vitro.Layout
  alias Vitro.Layout.Box
  alias Vitro.Layout.Style
  alias Vitro.Node
  alias Vitro.Reconciler
  alias Vitro.TextMetrics.Cache

  describe "Box and Style normalization" do
    test "Box normalizes floats and checks equality" do
      b1 = Box.new(10, 20, 100, 50)
      assert b1 == %Box{x: 10.0, y: 20.0, width: 100.0, height: 50.0}
      assert is_float(b1.x) and is_float(b1.y) and is_float(b1.width) and is_float(b1.height)
      assert Box.equal?(b1, Box.new(10.0, 20.0, 100.0, 50.0))
      refute Box.equal?(b1, Box.new(10.0, 20.0, 101.0, 50.0))
    end

    test "Style.from_map/1 expands padding and margin shorthands" do
      s1 = Style.from_map(%{padding: 10, margin: {5, 15}})
      assert s1.padding == {10.0, 10.0, 10.0, 10.0}
      assert s1.margin == {5.0, 15.0, 5.0, 15.0}

      s2 = Style.from_map(%{padding: {1, 2, 3, 4}, margin: 8})
      assert s2.padding == {1.0, 2.0, 3.0, 4.0}
      assert s2.margin == {8.0, 8.0, 8.0, 8.0}
    end
  end

  defp build_nodes(tree) do
    {state, _ops, _dirty, _events} = Reconciler.reconcile(Reconciler.new(), tree)
    {state.nodes, state.root_id}
  end

  defp frame_map(changed_frames), do: Map.new(changed_frames)

  describe "column and row flexbox, padding, margin, gap, flex_grow, and clamping" do
    test "window defaults to viewport and lays out column children with padding, margin, gap, flex_grow" do
      tree =
        Node.window([padding: 10, gap: 10], [
          Node.view(height: 50),
          Node.view(flex_grow: 1.0, margin: {5, 0}),
          Node.view(flex_grow: 2.0)
        ])

      {nodes, root_id} = build_nodes(tree)
      {lstate, changed} = Layout.compute(Layout.new(), nodes, root_id, viewport: {400.0, 300.0})
      frames = frame_map(changed)

      assert frames[1] == Box.new(0.0, 0.0, 400.0, 300.0)

      # Inner height = 300 - 20 (padding) = 280; gaps = 2 * 10 = 20; fixed = 50; margin = 10 -> remaining = 200
      # flex_grow 1 gets 200/3, flex_grow 2 gets 400/3? Let's use exact divisible numbers:
      # 280 - 20 - 50 - 10 = 200. Let's check exact ratios:
      assert_in_delta frames[2].x, 10.0, 1.0e-4
      assert_in_delta frames[2].y, 10.0, 1.0e-4
      assert_in_delta frames[2].width, 380.0, 1.0e-4
      assert_in_delta frames[2].height, 50.0, 1.0e-4

      # Child 3 starts after child 2 (10 + 50) + gap (10) + top margin (5) = 75
      assert_in_delta frames[3].y, 75.0, 1.0e-4
      assert_in_delta frames[3].height, 200.0 / 3.0, 1.0e-3

      # Child 4 gets 2x flex_grow
      assert_in_delta frames[4].height, 400.0 / 3.0, 1.0e-3
      assert map_size(lstate.frames) == 4
    end

    test "row direction with percent sizing, min/max clamping, and flex_shrink" do
      tree =
        Node.window([direction: :row, width: 400, height: 200], [
          Node.view(width: {:percent, 25}, height: {:percent, 50}, flex_shrink: 0.0),
          Node.view(width: 200, min_width: 120, max_width: 150, height: 80),
          Node.view(width: 300, flex_shrink: 1.0, height: 80)
        ])

      {nodes, root_id} = build_nodes(tree)
      {_lstate, changed} = Layout.compute(Layout.new(), nodes, root_id, viewport: {400.0, 200.0})
      frames = frame_map(changed)

      # Child 2: 25% of 400 = 100, 50% of 200 = 100
      assert_in_delta frames[2].width, 100.0, 1.0e-4
      assert_in_delta frames[2].height, 100.0, 1.0e-4

      # Child 3: clamped to max_width 150 before/during shrink (with default flex_shrink 1.0, shrinks with child 4)
      assert frames[3].width >= 120.0
      assert frames[3].width <= 150.0
      # Total row width should fit inside 400
      assert_in_delta frames[2].width + frames[3].width + frames[4].width, 400.0, 1.0e-3
    end
  end

  describe "justify, align, and absolute positioning" do
    test "justify modes distribute remaining space properly" do
      for {justify, expected_xs} <- [
            {:start, [0.0, 20.0, 40.0]},
            {:center, [30.0, 50.0, 70.0]},
            {:end, [60.0, 80.0, 100.0]},
            {:space_between, [0.0, 50.0, 100.0]},
            {:space_around, [10.0, 50.0, 90.0]},
            {:space_evenly, [15.0, 50.0, 85.0]}
          ] do
        # Container width 120, 3 children width 20 each -> 60 free space
        tree =
          Node.window([direction: :row, justify: justify, width: 120, height: 100], [
            Node.view(width: 20, height: 20),
            Node.view(width: 20, height: 20),
            Node.view(width: 20, height: 20)
          ])

        {nodes, root_id} = build_nodes(tree)
        {_ls, changed} = Layout.compute(Layout.new(), nodes, root_id, viewport: {120.0, 100.0})
        frames = frame_map(changed)

        got_xs = [frames[2].x, frames[3].x, frames[4].x]

        Enum.zip(got_xs, expected_xs)
        |> Enum.each(fn {got, exp} ->
          assert_in_delta got, exp, 1.0e-4, "justify=#{inspect(justify)} got=#{inspect(got_xs)}"
        end)
      end
    end

    test "align modes position cross axis properly" do
      for {align, expected_y, expected_h} <- [
            {:stretch, 0.0, 100.0},
            {:start, 0.0, 20.0},
            {:center, 40.0, 20.0},
            {:end, 80.0, 20.0}
          ] do
        tree =
          Node.window([direction: :row, align: align, width: 200, height: 100], [
            if(align == :stretch,
              do: Node.view(width: 40),
              else: Node.view(width: 40, height: 20)
            )
          ])

        {nodes, root_id} = build_nodes(tree)
        {_ls, changed} = Layout.compute(Layout.new(), nodes, root_id, viewport: {200.0, 100.0})
        frames = frame_map(changed)

        assert_in_delta frames[2].y, expected_y, 1.0e-4
        assert_in_delta frames[2].height, expected_h, 1.0e-4
      end
    end

    test "position: :absolute excludes child from flex flow and respects top/left/right/bottom" do
      tree =
        Node.window([padding: 10, width: 300, height: 200], [
          Node.view(height: 50),
          Node.view(position: :absolute, top: 15, left: 25, width: 80, height: 30),
          Node.view(position: :absolute, right: 10, bottom: 10, width: 60, height: 40),
          Node.view(height: 40)
        ])

      {nodes, root_id} = build_nodes(tree)
      {_ls, changed} = Layout.compute(Layout.new(), nodes, root_id, viewport: {300.0, 200.0})
      frames = frame_map(changed)

      # Relative flow children ignore the two absolute nodes
      assert_in_delta frames[2].y, 10.0, 1.0e-4
      assert_in_delta frames[5].y, 60.0, 1.0e-4

      # Absolute top/left relative to parent box (0,0) or padding
      assert_in_delta frames[3].x, 25.0, 1.0e-4
      assert_in_delta frames[3].y, 15.0, 1.0e-4
      assert_in_delta frames[3].width, 80.0, 1.0e-4
      assert_in_delta frames[3].height, 30.0, 1.0e-4

      # Absolute right/bottom
      assert_in_delta frames[4].x, 230.0, 1.0e-4
      assert_in_delta frames[4].y, 150.0, 1.0e-4
    end
  end

  describe "text auto sizing and incremental dirty_ids skipping" do
    test "measures :text nodes with :auto size via TextMetrics.Cache" do
      cache_name = :"layout_test_cache_#{System.unique_integer([:positive])}"
      {:ok, _} = start_supervised({Cache, name: cache_name})

      tree =
        Node.window([width: 100, height: 200, align: :start], [
          Node.text("1234567890", font_size: 10.0, line_height: 1.5)
        ])

      {nodes, root_id} = build_nodes(tree)

      {_ls, changed} =
        Layout.compute(Layout.new(), nodes, root_id,
          viewport: {100.0, 200.0},
          text_cache: cache_name
        )

      frames = frame_map(changed)
      # 10 chars * 6.0 = 60.0 width; 1 line * 10.0 * 1.5 = 15.0 height
      assert_in_delta frames[2].width, 60.0, 1.0e-4
      assert_in_delta frames[2].height, 15.0, 1.0e-4
      assert Cache.stats(cache_name).misses == 1
    end

    test "incremental dirty_ids skips clean subtrees and returns only changed frames" do
      t1 =
        Node.window([direction: :column, align: :start], [
          Node.view([height: 100], [Node.text("Clean branch")]),
          Node.view([height: 100, align: :start], [Node.text("Mutable branch")])
        ])

      {s1, _ops1, _dirty1, _} = Reconciler.reconcile(Reconciler.new(), t1)

      {ls1, changed1} =
        Layout.compute(Layout.new(), s1.nodes, s1.root_id, viewport: {400.0, 400.0})

      assert length(changed1) == 5

      # Empty dirty_ids with same viewport returns [] in O(1)
      {ls_noop, changed_noop} =
        Layout.compute(ls1, s1.nodes, s1.root_id,
          viewport: {400.0, 400.0},
          dirty_ids: MapSet.new()
        )

      assert changed_noop == []
      assert ls_noop == ls1

      # Update text content in second branch only
      t2 =
        Node.window([direction: :column, align: :start], [
          Node.view([height: 100], [Node.text("Clean branch")]),
          Node.view([height: 100, align: :start], [
            Node.text("Mutable branch with much longer text")
          ])
        ])

      {s2, _ops2, dirty2, _} = Reconciler.reconcile(s1, t2)

      {ls2, changed2} =
        Layout.compute(ls1, s2.nodes, s2.root_id,
          viewport: {400.0, 400.0},
          dirty_ids: dirty2
        )

      changed_ids = Enum.map(changed2, &elem(&1, 0))

      # Only node 5 (the changed text node) changed frame; clean branch nodes 2, 3, 4 did not change!
      assert 5 in changed_ids
      refute 2 in changed_ids
      refute 3 in changed_ids
      assert ls2.frames[5].width > ls1.frames[5].width

      frame_ops = Layout.to_frame_ops(changed2)
      assert Enum.all?(frame_ops, &match?({:set_frame, _, _, _, _, _}, &1))
    end

    test "shifts clean subtree coordinates when a sibling above changes height" do
      t1 =
        Node.window([direction: :column, align: :start], [
          Node.view(key: :top, width: 100, height: 40),
          Node.view([key: :bottom_group, width: 200, height: 60], [
            Node.text("Child", key: :child_txt)
          ])
        ])

      {s1, _ops1, _dirty1, _} = Reconciler.reconcile(Reconciler.new(), t1)
      {ls1, _} = Layout.compute(Layout.new(), s1.nodes, s1.root_id, viewport: {400.0, 400.0})
      assert ls1.frames[3].y == 40.0
      assert ls1.frames[4].y == 40.0

      t2 =
        Node.window([direction: :column, align: :start], [
          Node.view(key: :top, width: 100, height: 90),
          Node.view([key: :bottom_group, width: 200, height: 60], [
            Node.text("Child", key: :child_txt)
          ])
        ])

      {s2, _ops2, dirty2, _} = Reconciler.reconcile(s1, t2)

      {ls2, changed2} =
        Layout.compute(ls1, s2.nodes, s2.root_id, viewport: {400.0, 400.0}, dirty_ids: dirty2)

      changed_map = Map.new(changed2)

      assert ls2.frames[3].y == 90.0
      assert ls2.frames[4].y == 90.0
      assert changed_map[3].y == 90.0
      assert changed_map[4].y == 90.0
    end
  end
end
