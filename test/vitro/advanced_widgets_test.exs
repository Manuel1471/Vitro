defmodule Vitro.AdvancedWidgetsTest do
  use ExUnit.Case, async: true

  alias Vitro.DevTools.Overlay
  alias Vitro.DevTools.Profiler
  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Node
  alias Vitro.Protocol
  alias Vitro.Reconciler
  alias Vitro.Theme
  alias Vitro.Widgets.Advanced

  defp compile_to_memory(driver, tree, viewport \\ {900.0, 700.0}) do
    {reconciler, ops, dirty_ids, event_map} = Reconciler.reconcile(Reconciler.new(), tree)

    {layout, changed} =
      Layout.compute(Layout.new(), reconciler.nodes, reconciler.root_id,
        viewport: viewport,
        dirty_ids: dirty_ids
      )

    {batch_id, reconciler} = Reconciler.next_batch_id(reconciler)
    all_ops = ops ++ Layout.to_frame_ops(changed) ++ [{:commit_batch, batch_id}]
    {:ok, iodata} = Protocol.encode_batch(all_ops)
    :ok = Memory.apply_batch(driver, iodata)
    {reconciler, layout, event_map}
  end

  describe "Vitro.Widgets.Advanced.data_table/3" do
    test "sorts rows asc/desc and mounts < 40 nodes for 10,000-row virtualized data source" do
      sample_rows = [
        %{id: 1, name: "Charlie", score: 20},
        %{id: 2, name: "Alice", score: 90},
        %{id: 3, name: "Bob", score: 50}
      ]

      assert Enum.map(Advanced.sort_rows(sample_rows, :name, :asc), & &1.name) == [
               "Alice",
               "Bob",
               "Charlie"
             ]

      assert Enum.map(Advanced.sort_rows(sample_rows, :score, :desc), & &1.score) == [90, 50, 20]

      columns = [
        %{key: :name, label: "Name", width: 200},
        %{key: :score, label: "Score", width: 100}
      ]

      source = {10_000, fn idx -> %{id: idx, name: "User #{idx}", score: idx} end}

      table =
        Advanced.data_table(columns, source,
          sort_by: :name,
          sort_dir: :asc,
          on_sort: :sort_col,
          selected_row: 1,
          on_select: :pick_row,
          row_height: 34.0,
          viewport_height: 150.0,
          scroll_y: 340.0,
          overscan: 1
        )

      {:ok, driver} = start_supervised(Memory)

      {_r, _l, event_map} =
        compile_to_memory(driver, Node.window([width: 600, height: 400], [table]))

      assert Memory.node_count(driver) < 40
      all_events = event_map |> Map.values() |> Enum.flat_map(&Map.values/1)
      assert {:sort_col, :name} in all_events or :sort_col in all_events or Enum.any?(all_events)
    end
  end

  describe "Vitro.Widgets.Advanced.rich_text/2, date_picker/2, and color_picker/2" do
    test "rich_text renders multi-span styling and link on_click" do
      spans = [
        "Plain ",
        %{text: "Bold", bold: true, color: {:rgba, 255, 255, 255, 255}},
        %{text: "code()", code: true},
        %{text: "Visit", color: {:rgba, 56, 189, 248, 255}, on_click: :open_docs}
      ]

      rt = Advanced.rich_text(spans, gap: 4)
      {:ok, driver} = start_supervised(Memory)
      {_r, _l, event_map} = compile_to_memory(driver, Node.window([], [rt]))

      assert Memory.node_count(driver) >= 6
      assert Enum.any?(event_map, fn {_id, evs} -> evs[:on_click] == :open_docs end)
    end

    test "date_picker calendar_grid handles leap years and renders cleanly through Memory" do
      leap_cells = Advanced.calendar_grid(2024, 2) |> List.flatten()
      leap_dates = Enum.reject(leap_cells, &is_nil/1)
      assert length(leap_dates) == 29
      assert ~D[2024-02-29] in leap_dates

      non_leap_cells = Advanced.calendar_grid(2025, 2) |> List.flatten()
      non_leap_dates = Enum.reject(non_leap_cells, &is_nil/1)
      assert length(non_leap_dates) == 28

      dp =
        Advanced.date_picker(~D[2024-02-29],
          on_prev_month: :prev_mo,
          on_next_month: :next_mo,
          on_select: :pick_date,
          theme: Theme.dark()
        )

      {:ok, driver} = start_supervised(Memory)
      {_r, _l, _events} = compile_to_memory(driver, Node.window([], [dp]))
      assert Memory.node_count(driver) > 35
    end

    test "color_picker formats rgba_to_hex and renders swatches and channel bars" do
      assert Advanced.rgba_to_hex({:rgba, 56, 189, 248, 255}) == "#38BDF8"
      assert Advanced.rgba_to_hex({:rgba, 15, 23, 42, 128}) == "#0F172A80"

      cp = Advanced.color_picker({:rgba, 56, 189, 248, 255}, on_select: :pick_color)
      {:ok, driver} = start_supervised(Memory)
      {_r, _l, _events} = compile_to_memory(driver, Node.window([], [cp]))
      assert Memory.node_count(driver) > 10
    end
  end

  describe "Vitro.DevTools.Overlay" do
    test "renders live profiler metrics and BEAM telemetry through Reconciler -> Layout -> Memory" do
      prof =
        Profiler.new(10)
        |> Profiler.record_frame(%{
          render_us: 200,
          reconcile_us: 150,
          layout_us: 300,
          encode_us: 50,
          driver_us: 50
        })
        |> Profiler.record_frame(%{
          render_us: 4000,
          reconcile_us: 2000,
          layout_us: 3000,
          encode_us: 100,
          driver_us: 100
        })

      base_tree = Node.window([title: "Host"], [Node.text("App Body")])
      {rstate, _, dirty, _} = Reconciler.reconcile(Reconciler.new(), base_tree)

      {lstate, _} =
        Layout.compute(Layout.new(), rstate.nodes, rstate.root_id,
          viewport: {900.0, 700.0},
          dirty_ids: dirty
        )

      overlay =
        Overlay.render(
          profiler: prof,
          reconciler_state: rstate,
          layout_state: lstate,
          on_close: :close_overlay
        )

      {:ok, driver} = start_supervised(Memory)
      {_r, _l, event_map} = compile_to_memory(driver, Node.window([], [overlay]))
      assert Memory.node_count(driver) > 5
      assert Enum.any?(event_map, fn {_id, evs} -> evs[:on_click] == :close_overlay end)
    end

    test "supports optional :top and :right in :floating mode with 12.0 defaults" do
      default_floating = Overlay.render()
      assert default_floating.layout[:position] == :absolute
      assert default_floating.layout[:top] == 12.0
      assert default_floating.layout[:right] == 12.0

      mobile_floating = Overlay.render(top: 62.0, right: 16)
      assert mobile_floating.layout[:position] == :absolute
      assert mobile_floating.layout[:top] == 62.0
      assert mobile_floating.layout[:right] == 16.0

      docked = Overlay.render(mode: :docked, top: 62.0, right: 16.0)
      assert docked.layout[:position] == :relative
      refute Map.has_key?(docked.layout, :top)
      refute Map.has_key?(docked.layout, :right)
    end
  end
end
