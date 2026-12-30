defmodule Vitro.Primitive do
  @moduledoc """
  Registry and metadata for Vitro's 7 native UI primitives.

  Each primitive maps to a deterministic 1-byte wire tag (`0x01..0x07`) used by
  `Vitro.Protocol` and defines its allowed properties and property categories.
  """

  @typedoc "Supported native UI primitive atom."
  @type t :: :window | :view | :text | :text_input | :image | :scroll_view | :canvas

  @typedoc "1-byte wire tag for a primitive."
  @type tag :: 1..7

  @typedoc "Property classification used by layout, renderer, and event dispatch."
  @type prop_category :: :layout | :visual | :event | :unknown

  @primitives [
    {:window, 0x01},
    {:view, 0x02},
    {:text, 0x03},
    {:text_input, 0x04},
    {:image, 0x05},
    {:scroll_view, 0x06},
    {:canvas, 0x07}
  ]

  @primitive_atoms Enum.map(@primitives, &elem(&1, 0))

  @layout_props [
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
    :align,
    :justify,
    :direction,
    :position
  ]

  @visual_props [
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
    :align,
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
    :antialias,
    :a11y_label,
    :a11y_role,
    :shadow_opacity,
    :shadow_radius,
    :shadow_offset_y,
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

  @event_props [
    :on_click,
    :on_change,
    :on_focus,
    :on_blur,
    :on_key_down,
    :on_key_up,
    :on_scroll,
    :on_close,
    :on_resize,
    :on_drop
  ]

  @allowed_props %{
    window: [
      :title,
      :width,
      :height,
      :min_width,
      :min_height,
      :max_width,
      :max_height,
      :padding,
      :gap,
      :align,
      :justify,
      :direction,
      :resizable,
      :visible,
      :background_color,
      :background_gradient,
      :vibrancy,
      :animate_ms,
      :on_close,
      :on_resize,
      :on_focus,
      :on_blur,
      :on_key_down,
      :on_key_up,
      :on_click,
      :on_drop,
      :a11y_label,
      :a11y_role
    ],
    view: [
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
      :align,
      :justify,
      :direction,
      :position,
      :background_color,
      :background_gradient,
      :vibrancy,
      :animate_ms,
      :border_color,
      :border_width,
      :border_radius,
      :opacity,
      :clip,
      :visible,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_click,
      :on_focus,
      :on_blur,
      :on_key_down,
      :on_key_up,
      :on_drop
    ],
    text: [
      :width,
      :height,
      :min_width,
      :min_height,
      :max_width,
      :max_height,
      :margin,
      :flex_grow,
      :flex_shrink,
      :position,
      :content,
      :font_family,
      :font_size,
      :font_weight,
      :color,
      :align,
      :line_height,
      :max_lines,
      :selectable,
      :tabular_nums,
      :letter_spacing,
      :text_overflow,
      :visible,
      :opacity,
      :animate_ms,
      :background_color,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_click,
      :on_drop
    ],
    text_input: [
      :width,
      :height,
      :min_width,
      :min_height,
      :max_width,
      :max_height,
      :padding,
      :margin,
      :flex_grow,
      :flex_shrink,
      :position,
      :value,
      :placeholder,
      :font_family,
      :font_size,
      :color,
      :placeholder_color,
      :multiline,
      :secure,
      :disabled,
      :max_length,
      :tabular_nums,
      :letter_spacing,
      :background_color,
      :background_gradient,
      :vibrancy,
      :focus_ring_color,
      :animate_ms,
      :border_color,
      :border_width,
      :border_radius,
      :visible,
      :opacity,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_change,
      :on_focus,
      :on_blur,
      :on_key_down,
      :on_key_up,
      :on_drop
    ],
    image: [
      :width,
      :height,
      :min_width,
      :min_height,
      :max_width,
      :max_height,
      :margin,
      :flex_grow,
      :flex_shrink,
      :position,
      :source,
      :symbol,
      :symbol_color,
      :fit,
      :opacity,
      :animate_ms,
      :border_radius,
      :visible,
      :background_color,
      :background_gradient,
      :border_color,
      :border_width,
      :clip,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_click,
      :on_drop
    ],
    scroll_view: [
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
      :align,
      :justify,
      :direction,
      :position,
      :scroll_x,
      :scroll_y,
      :content_width,
      :content_height,
      :show_scrollbars,
      :background_color,
      :background_gradient,
      :vibrancy,
      :animate_ms,
      :border_color,
      :border_width,
      :border_radius,
      :opacity,
      :clip,
      :visible,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_scroll,
      :on_click,
      :on_drop
    ],
    canvas: [
      :width,
      :height,
      :min_width,
      :min_height,
      :max_width,
      :max_height,
      :margin,
      :flex_grow,
      :flex_shrink,
      :position,
      :commands,
      :antialias,
      :background_color,
      :background_gradient,
      :animate_ms,
      :border_color,
      :border_width,
      :border_radius,
      :opacity,
      :clip,
      :visible,
      :z_index,
      :shadow_opacity,
      :shadow_radius,
      :shadow_offset_y,
      :a11y_label,
      :a11y_role,
      :on_click,
      :on_drop
    ]
  }

  @doc """
  Returns the ordered list of all supported UI primitive atoms.
  """
  @spec all() :: [t()]
  def all, do: @primitive_atoms

  @doc """
  Returns `true` if `primitive` is one of the 7 supported primitives.
  """
  @spec valid?(term()) :: boolean()
  def valid?(primitive) when primitive in @primitive_atoms, do: true
  def valid?(_other), do: false

  @doc """
  Encodes a primitive atom into its 1-byte wire protocol tag (`1..7`).
  """
  @spec to_tag(term()) :: {:ok, tag()} | {:error, {:unknown_primitive, term()}}
  for {primitive, tag} <- @primitives do
    def to_tag(unquote(primitive)), do: {:ok, unquote(tag)}
  end

  def to_tag(other), do: {:error, {:unknown_primitive, other}}

  @doc """
  Decodes a 1-byte wire protocol tag (`1..7`) into its primitive atom.
  """
  @spec from_tag(term()) :: {:ok, t()} | {:error, {:unknown_tag, term()}}
  for {primitive, tag} <- @primitives do
    def from_tag(unquote(tag)), do: {:ok, unquote(primitive)}
  end

  def from_tag(other), do: {:error, {:unknown_tag, other}}

  @doc """
  Returns the list of allowed property atoms for a given primitive.
  """
  @spec allowed_props(term()) :: {:ok, [atom()]} | {:error, {:unknown_primitive, term()}}
  for {primitive, props} <- @allowed_props do
    def allowed_props(unquote(primitive)), do: {:ok, unquote(props)}
  end

  def allowed_props(other), do: {:error, {:unknown_primitive, other}}

  @doc """
  Classifies a property atom as `:layout`, `:visual`, `:event`, or `:unknown`.
  """
  @spec prop_category(term()) :: prop_category()
  for prop <- @layout_props do
    def prop_category(unquote(prop)), do: :layout
  end

  for prop <- @visual_props -- @layout_props do
    def prop_category(unquote(prop)), do: :visual
  end

  for prop <- @event_props do
    def prop_category(unquote(prop)), do: :event
  end

  def prop_category(_other), do: :unknown
end
