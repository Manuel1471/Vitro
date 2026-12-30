defmodule Vitro.Layout.Box do
  @moduledoc """
  Axis-aligned floating-point bounding box produced by `Vitro.Layout`.
  """

  defstruct x: 0.0, y: 0.0, width: 0.0, height: 0.0

  @type t :: %__MODULE__{
          x: float(),
          y: float(),
          width: float(),
          height: float()
        }

  @doc """
  Constructs a `Vitro.Layout.Box` normalizing all coordinates and dimensions to floats.
  """
  @spec new(number(), number(), number(), number()) :: t()
  def new(x, y, width, height)
      when is_number(x) and is_number(y) and is_number(width) and is_number(height) do
    %__MODULE__{
      x: x * 1.0,
      y: y * 1.0,
      width: width * 1.0,
      height: height * 1.0
    }
  end

  @doc """
  Returns `true` if `a` and `b` represent identical box coordinates and dimensions.
  """
  @spec equal?(term(), term()) :: boolean()
  def equal?(%__MODULE__{} = a, %__MODULE__{} = b) do
    a.x == b.x and a.y == b.y and a.width == b.width and a.height == b.height
  end

  def equal?(_a, _b), do: false
end
