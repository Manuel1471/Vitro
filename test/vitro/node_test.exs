defmodule Vitro.NodeTest do
  use ExUnit.Case, async: true

  alias Vitro.Node

  defmodule DummyComponent do
  end

  describe "Node.new/3 prop partitioning and metadata" do
    test "partitions layout, visual, and event props from keyword list or map" do
      node =
        Node.new(
          :view,
          [
            key: :card_1,
            memo: {:v, 1},
            width: 200,
            height: 100,
            padding: 12,
            margin: {4, 8},
            gap: 6,
            flex_grow: 1.0,
            flex_shrink: 0.0,
            direction: :row,
            justify: :space_between,
            position: :absolute,
            top: 10,
            left: 20,
            right: 5,
            bottom: 5,
            background_color: {:rgba, 255, 255, 255, 255},
            border_width: 1.0,
            opacity: 0.9,
            visible: true,
            on_click: :clicked,
            on_focus: :focused
          ],
          []
        )

      assert node.type == :view
      assert node.key == :card_1
      assert node.memo == {:v, 1}
      assert node.children == []

      assert node.layout == %{
               width: 200,
               height: 100,
               padding: 12,
               margin: {4, 8},
               gap: 6,
               flex_grow: 1.0,
               flex_shrink: 0.0,
               direction: :row,
               justify: :space_between,
               position: :absolute,
               top: 10,
               left: 20,
               right: 5,
               bottom: 5
             }

      assert node.visual == %{
               background_color: {:rgba, 255, 255, 255, 255},
               border_width: 1.0,
               opacity: 0.9,
               visible: true
             }

      assert node.events == %{on_click: :clicked, on_focus: :focused}

      # Map input works identically
      map_node = Node.new(:view, %{width: 50, color: {:rgba, 0, 0, 0, 255}, on_click: :tap})
      assert map_node.layout == %{width: 50}
      assert map_node.visual == %{color: {:rgba, 0, 0, 0, 255}}
      assert map_node.events == %{on_click: :tap}
    end

    test "places :align in visual for :text and in layout for containers" do
      text_node = Node.new(:text, content: "Hi", align: :center, width: 100)
      assert text_node.visual[:align] == :center
      refute Map.has_key?(text_node.layout, :align)
      assert text_node.layout[:width] == 100

      view_node = Node.new(:view, align: :center, opacity: 0.5)
      assert view_node.layout[:align] == :center
      refute Map.has_key?(view_node.visual, :align)
      assert view_node.visual[:opacity] == 0.5
    end
  end

  describe "convenience builders" do
    test "window, view, text, text_input, image, scroll_view, canvas, and component builders" do
      child = Node.text("Hello", font_size: 16.0, color: {:rgba, 10, 20, 30, 255})
      assert child.type == :text
      assert child.visual.content == "Hello"
      assert child.visual.font_size == 16.0
      assert child.visual.color == {:rgba, 10, 20, 30, 255}

      input = Node.text_input(value: "abc", placeholder: "Type...", on_change: :edited)
      assert input.type == :text_input
      assert input.visual.value == "abc"
      assert input.visual.placeholder == "Type..."
      assert input.events == %{on_change: :edited}

      img = Node.image(source: "/logo.png", fit: :contain, width: 64)
      assert img.type == :image
      assert img.visual.source == "/logo.png"
      assert img.visual.fit == :contain
      assert img.layout.width == 64

      canvas = Node.canvas(antialias: true, width: 100, height: 100)
      assert canvas.type == :canvas
      assert canvas.visual.antialias == true

      scroll = Node.scroll_view([direction: :vertical, show_scrollbars: false], [child])
      assert scroll.type == :scroll_view
      assert scroll.layout.direction == :vertical
      assert scroll.visual.show_scrollbars == false
      assert scroll.children == [child]

      view = Node.view([gap: 8, key: :main], [input, img, canvas, scroll])
      assert view.type == :view
      assert view.key == :main
      assert length(view.children) == 4

      win = Node.window([title: "Test App", width: 800, height: 600], [view])
      assert win.type == :window
      assert win.visual.title == "Test App"
      assert win.layout == %{width: 800, height: 600}
      assert win.children == [view]

      comp = Node.component(DummyComponent, :counter_1, %{initial: 5})
      assert comp.type == :component
      assert comp.key == {:component, DummyComponent, :counter_1}
      assert comp.visual == %{module: DummyComponent, id: :counter_1, props: %{initial: 5}}
    end
  end
end
