defmodule Vitro.Phase0IntegrationTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Memory
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  test "end-to-end 1,000-node UI tree, binary batch, text cache, and event dispatch" do
    cache_name = :"phase0_integ_cache_#{System.unique_integer([:positive])}"
    {:ok, _cache} = start_supervised({Cache, name: cache_name})
    {:ok, driver} = start_supervised({Memory, text_cache: cache_name})
    assert :ok = Memory.subscribe(driver, self())

    # Build a 1,000-node UI tree:
    # - node 1: :window
    # - node 2: :scroll_view inside window
    # - nodes 3..202: 200 :view rows inside scroll_view
    # - nodes 203..1000: 798 leaf nodes (:text, :text_input, :image, :canvas) distributed across rows
    ops = [
      {:create_node, 1, :window},
      {:update_props, 1, %{title: "Vitro Phase 0", width: 1280, height: 800, resizable: true}},
      {:set_frame, 1, 0.0, 0.0, 1280.0, 800.0},
      {:create_node, 2, :scroll_view},
      {:update_props, 2, %{direction: :vertical, content_height: 8000.0}},
      {:set_frame, 2, 0.0, 0.0, 1280.0, 800.0},
      {:insert_child, 1, 2, 0}
    ]

    row_ops =
      Enum.flat_map(3..202, fn id ->
        [
          {:create_node, id, :view},
          {:update_props, id, %{background_color: {:rgba, 240, 240, 245, 255}, visible: true}},
          {:set_frame, id, 0.0, (id - 3) * 40.0, 1280.0, 40.0},
          {:insert_child, 2, id, id - 3}
        ]
      end)

    leaf_types = {:text, :text_input, :image, :canvas}

    {leaf_ops, text_queries} =
      Enum.map_reduce(203..1000, [], fn id, queries_acc ->
        parent_id = 3 + rem(id - 203, 200)
        kind = elem(leaf_types, rem(id, 4))

        props =
          case kind do
            :text -> %{content: "Row #{parent_id} label #{id}", font_size: 14.0, align: :left}
            :text_input -> %{value: "", placeholder: "Edit #{id}", disabled: false}
            :image -> %{source: "/assets/icon.png", fit: :contain}
            :canvas -> %{antialias: true, commands: <<1, 2, 3, 4>>}
          end

        node_ops = [
          {:create_node, id, kind},
          {:update_props, id, props},
          {:set_frame, id, 8.0, 4.0, 200.0, 32.0},
          {:insert_child, parent_id, id, id}
        ]

        new_acc =
          if kind == :text do
            [Query.new(text: props.content, font_size: 14.0) | queries_acc]
          else
            queries_acc
          end

        {node_ops, new_acc}
      end)

    all_ops = ops ++ row_ops ++ List.flatten(leaf_ops) ++ [{:commit_batch, 1}]

    t0 = System.monotonic_time(:microsecond)
    {:ok, iodata} = Protocol.encode_batch(all_ops)
    assert :ok = Memory.apply_batch(driver, iodata)
    elapsed_us = System.monotonic_time(:microsecond) - t0

    assert Memory.node_count(driver) == 1000
    assert Memory.batch_history(driver) == [1]
    # Generous CI sanity threshold (well under 500ms even on slow machines)
    assert elapsed_us < 500_000

    # Measure text via Cache-backed driver (cold then warm)
    text_queries = Enum.reverse(text_queries)
    assert {:ok, results1} = Memory.measure_text(driver, text_queries)
    assert length(results1) == length(text_queries)
    assert Enum.all?(results1, &match?(%Result{}, &1))

    assert {:ok, results2} = Memory.measure_text(driver, text_queries)
    assert results1 == results2
    stats = Cache.stats(cache_name)
    assert stats.misses == length(text_queries)
    assert stats.hits == length(text_queries)

    # Simulate incoming binary events across all major event categories
    events = [
      %Event{
        type: :pointer_down,
        node_id: 203,
        data: %{x: 12.0, y: 16.0, button: 1, modifiers: 0}
      },
      %Event{type: :key_down, node_id: 204, data: %{key_code: 65, modifiers: 0, text: "a"}},
      %Event{type: :text_changed, node_id: 204, data: %{text: "a"}},
      %Event{type: :focus_changed, node_id: 204, data: %{focused: true}},
      %Event{type: :scroll, node_id: 2, data: %{scroll_x: 0.0, scroll_y: 120.5}},
      %Event{type: :window_resize, node_id: 1, data: %{width: 1440.0, height: 900.0}},
      %Event{type: :window_close, node_id: 1, data: %{}}
    ]

    for ev <- events do
      bin = Event.encode!(ev)
      assert :ok = Memory.simulate_event(driver, bin)
      assert_receive {:vitro_event, received}
      assert received.type == ev.type
      assert received.node_id == ev.node_id
    end
  end
end
