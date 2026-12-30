defmodule Vitro.TextMetrics.Query do
  @moduledoc """
  Canonical query parameters for measuring text layout metrics.
  """

  defstruct text: "",
            font_family: "system",
            font_size: 14.0,
            font_weight: :regular,
            max_width: :infinity,
            line_height: 1.2

  @type t :: %__MODULE__{
          text: String.t(),
          font_family: String.t(),
          font_size: float(),
          font_weight: atom(),
          max_width: :infinity | number(),
          line_height: float()
        }

  @doc """
  Builds a normalized `Vitro.TextMetrics.Query` struct, coercing numeric
  `:font_size` and `:line_height` values to floats for canonical cache keys.
  """
  @spec new(t() | Keyword.t() | map()) :: t()
  def new(attrs \\ [])

  def new(%__MODULE__{} = query) do
    normalize(query)
  end

  def new(attrs) do
    __MODULE__
    |> struct!(attrs)
    |> normalize()
  end

  @doc """
  Returns a compact canonical tuple suitable for ETS cache lookups.
  """
  @spec cache_key(t()) :: tuple()
  def cache_key(%__MODULE__{
        text: text,
        font_family: font_family,
        font_size: font_size,
        font_weight: font_weight,
        max_width: max_width,
        line_height: line_height
      }) do
    {text, font_family, to_float(font_size), font_weight, max_width, to_float(line_height)}
  end

  defp normalize(%__MODULE__{font_size: font_size, line_height: line_height} = query) do
    %{
      query
      | font_size: to_float(font_size),
        line_height: to_float(line_height)
    }
  end

  defp to_float(value) when is_float(value), do: value
  defp to_float(value) when is_integer(value), do: :erlang.float(value)
  defp to_float(value), do: value
end
