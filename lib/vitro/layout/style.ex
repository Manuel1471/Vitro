defmodule Vitro.Layout.Style do
  @moduledoc """
  Normalized Flexbox layout style properties for a `Vitro` node.
  """

  defstruct direction: :column,
            width: :auto,
            height: :auto,
            min_width: 0.0,
            min_height: 0.0,
            max_width: :infinity,
            max_height: :infinity,
            padding: {0.0, 0.0, 0.0, 0.0},
            margin: {0.0, 0.0, 0.0, 0.0},
            gap: 0.0,
            flex_grow: 0.0,
            flex_shrink: 1.0,
            align: :stretch,
            justify: :start,
            position: :relative,
            top: nil,
            left: nil,
            right: nil,
            bottom: nil

  @type dimension :: :auto | float() | {:percent, float()}
  @type max_dimension :: :infinity | float()
  @type edges :: {float(), float(), float(), float()}

  @type t :: %__MODULE__{
          direction: :column | :row,
          width: dimension(),
          height: dimension(),
          min_width: float(),
          min_height: float(),
          max_width: max_dimension(),
          max_height: max_dimension(),
          padding: edges(),
          margin: edges(),
          gap: float(),
          flex_grow: float(),
          flex_shrink: float(),
          align: :stretch | :start | :center | :end,
          justify: :start | :center | :end | :space_between | :space_around | :space_evenly,
          position: :relative | :absolute,
          top: float() | nil,
          left: float() | nil,
          right: float() | nil,
          bottom: float() | nil
        }

  @doc """
  Converts a layout property map into a normalized `Vitro.Layout.Style` struct.

  Normalizes numeric fields to floats and expands `padding` / `margin` shorthands:
  - `p` -> `{p, p, p, p}`
  - `{v, h}` -> `{v, h, v, h}`
  - `{t, r, b, l}` -> `{t, r, b, l}`
  """
  @spec from_map(t() | map() | nil) :: t()
  def from_map(%__MODULE__{} = style), do: style
  def from_map(nil), do: %__MODULE__{}
  def from_map(map) when is_map(map) and map_size(map) == 0, do: %__MODULE__{}

  def from_map(map) when is_map(map) do
    :maps.fold(&put_field/3, %__MODULE__{}, map)
  end

  defp put_field(:direction, v, acc) when v in [:column, :row], do: %{acc | direction: v}
  defp put_field(:width, v, acc), do: %{acc | width: normalize_dim(v)}
  defp put_field(:height, v, acc), do: %{acc | height: normalize_dim(v)}
  defp put_field(:min_width, v, acc) when is_number(v), do: %{acc | min_width: v * 1.0}
  defp put_field(:min_height, v, acc) when is_number(v), do: %{acc | min_height: v * 1.0}
  defp put_field(:max_width, v, acc), do: %{acc | max_width: normalize_max_dim(v)}
  defp put_field(:max_height, v, acc), do: %{acc | max_height: normalize_max_dim(v)}
  defp put_field(:padding, v, acc), do: %{acc | padding: normalize_edges(v)}
  defp put_field(:margin, v, acc), do: %{acc | margin: normalize_edges(v)}
  defp put_field(:gap, v, acc) when is_number(v), do: %{acc | gap: v * 1.0}
  defp put_field(:flex_grow, v, acc) when is_number(v), do: %{acc | flex_grow: v * 1.0}
  defp put_field(:flex_shrink, v, acc) when is_number(v), do: %{acc | flex_shrink: v * 1.0}

  defp put_field(:align, v, acc) when v in [:stretch, :start, :center, :end],
    do: %{acc | align: v}

  defp put_field(:justify, v, acc)
       when v in [:start, :center, :end, :space_between, :space_around, :space_evenly],
       do: %{acc | justify: v}

  defp put_field(:position, v, acc) when v in [:relative, :absolute],
    do: %{acc | position: v}

  defp put_field(:top, v, acc), do: %{acc | top: normalize_offset(v)}
  defp put_field(:left, v, acc), do: %{acc | left: normalize_offset(v)}
  defp put_field(:right, v, acc), do: %{acc | right: normalize_offset(v)}
  defp put_field(:bottom, v, acc), do: %{acc | bottom: normalize_offset(v)}
  defp put_field(_key, _v, acc), do: acc

  defp normalize_dim(:auto), do: :auto
  defp normalize_dim({:percent, pct}) when is_number(pct), do: {:percent, pct * 1.0}
  defp normalize_dim(v) when is_number(v), do: v * 1.0
  defp normalize_dim(_), do: :auto

  defp normalize_max_dim(:infinity), do: :infinity
  defp normalize_max_dim(v) when is_number(v), do: v * 1.0
  defp normalize_max_dim(_), do: :infinity

  defp normalize_offset(nil), do: nil
  defp normalize_offset(v) when is_number(v), do: v * 1.0
  defp normalize_offset(_), do: nil

  defp normalize_edges(p) when is_number(p) do
    f = p * 1.0
    {f, f, f, f}
  end

  defp normalize_edges({v, h}) when is_number(v) and is_number(h) do
    fv = v * 1.0
    fh = h * 1.0
    {fv, fh, fv, fh}
  end

  defp normalize_edges({t, r, b, l})
       when is_number(t) and is_number(r) and is_number(b) and is_number(l) do
    {t * 1.0, r * 1.0, b * 1.0, l * 1.0}
  end

  defp normalize_edges(_), do: {0.0, 0.0, 0.0, 0.0}
end
