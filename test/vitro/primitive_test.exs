defmodule Vitro.PrimitiveTest do
  use ExUnit.Case, async: true

  alias Vitro.Primitive

  @expected_primitives [
    {:window, 0x01},
    {:view, 0x02},
    {:text, 0x03},
    {:text_input, 0x04},
    {:image, 0x05},
    {:scroll_view, 0x06},
    {:canvas, 0x07}
  ]

  describe "all/0 and valid?/1" do
    test "all/0 returns all 7 primitives" do
      all = Primitive.all()
      assert length(all) == 7
      assert length(Enum.uniq(all)) == 7

      for {prim, _tag} <- @expected_primitives do
        assert prim in all
      end
    end

    test "valid?/1 returns true for all 7 primitives and false for unknown values" do
      for {prim, _tag} <- @expected_primitives do
        assert Primitive.valid?(prim)
      end

      for invalid <- [:button, :unknown, "window", "view", 1, 0x01, nil, true, %{}] do
        refute Primitive.valid?(invalid)
      end
    end
  end

  describe "to_tag/1 and from_tag/1" do
    test "round-trips all 7 primitives and tags 1..7" do
      for {prim, tag} <- @expected_primitives do
        assert {:ok, ^tag} = Primitive.to_tag(prim)
        assert {:ok, ^prim} = Primitive.from_tag(tag)
      end
    end

    test "to_tag/1 returns error tuple for unknown primitives" do
      for invalid <- [:button, :unknown, "window", 1, nil, :WINDOW] do
        assert {:error, {:unknown_primitive, ^invalid}} = Primitive.to_tag(invalid)
      end
    end

    test "from_tag/1 returns error tuple for unknown tags" do
      for invalid <- [0, 8, 9, 255, -1, :window, "1", nil] do
        assert {:error, {:unknown_tag, ^invalid}} = Primitive.from_tag(invalid)
      end
    end
  end

  describe "allowed_props/1" do
    test "returns expected allowed props for every primitive" do
      expected_props = %{
        window: [
          :title,
          :width,
          :height,
          :min_width,
          :min_height,
          :resizable,
          :visible,
          :background_color
        ],
        view: [
          :background_color,
          :border_color,
          :border_width,
          :border_radius,
          :opacity,
          :clip,
          :visible,
          :z_index
        ],
        text: [
          :content,
          :font_family,
          :font_size,
          :font_weight,
          :color,
          :align,
          :line_height,
          :max_lines,
          :selectable
        ],
        text_input: [
          :value,
          :placeholder,
          :font_family,
          :font_size,
          :color,
          :placeholder_color,
          :multiline,
          :secure,
          :disabled,
          :max_length
        ],
        image: [:source, :fit, :opacity, :border_radius],
        scroll_view: [
          :direction,
          :scroll_x,
          :scroll_y,
          :content_width,
          :content_height,
          :show_scrollbars
        ],
        canvas: [:commands, :antialias]
      }

      for {prim, expected} <- expected_props do
        assert {:ok, props} = Primitive.allowed_props(prim)
        assert is_list(props)

        for prop <- expected do
          assert prop in props, "expected #{inspect(prop)} in allowed_props(#{inspect(prim)})"
        end
      end
    end

    test "returns error for unknown primitive" do
      assert {:error, {:unknown_primitive, :button}} = Primitive.allowed_props(:button)
      assert {:error, {:unknown_primitive, nil}} = Primitive.allowed_props(nil)
    end
  end

  describe "prop_category/1" do
    test "classifies layout, visual, event, and unknown props" do
      layout_props = [
        :width,
        :height,
        :min_width,
        :min_height,
        :max_width,
        :max_height,
        :padding,
        :margin,
        :gap,
        :flex_grow,
        :flex_shrink,
        :justify,
        :direction,
        :position
      ]

      visual_props = [
        :title,
        :resizable,
        :visible,
        :background_color,
        :border_color,
        :border_width,
        :border_radius,
        :opacity,
        :clip,
        :z_index,
        :content,
        :font_family,
        :font_size,
        :font_weight,
        :color,
        :line_height,
        :max_lines,
        :selectable,
        :value,
        :placeholder,
        :placeholder_color,
        :multiline,
        :secure,
        :disabled,
        :max_length,
        :source,
        :fit,
        :scroll_x,
        :scroll_y,
        :content_width,
        :content_height,
        :show_scrollbars,
        :commands,
        :antialias
      ]

      event_props = [
        :on_click,
        :on_change,
        :on_focus,
        :on_blur,
        :on_key_down,
        :on_key_up,
        :on_scroll,
        :on_close,
        :on_resize
      ]

      for prop <- layout_props do
        assert Primitive.prop_category(prop) == :layout
      end

      for prop <- visual_props do
        assert Primitive.prop_category(prop) in [:visual, :layout, :event]
      end

      assert Primitive.prop_category(:background_color) == :visual
      assert Primitive.prop_category(:border_width) == :visual
      assert Primitive.prop_category(:opacity) == :visual
      assert Primitive.prop_category(:title) == :visual
      assert Primitive.prop_category(:commands) == :visual
      assert Primitive.prop_category(:align) in [:layout, :visual]

      for prop <- event_props do
        assert Primitive.prop_category(prop) == :event
      end

      for unknown <- [:nonexistent_prop, "width", 123, nil] do
        assert Primitive.prop_category(unknown) == :unknown
      end
    end
  end
end
