defmodule Vitro.Mobile.Lifecycle do
  @moduledoc """
  Pure state machine modeling mobile application lifecycle, device orientation,
  safe-area insets, software keyboard occlusion, and memory pressure warnings.
  """

  @valid_states [:active, :inactive, :background, :suspended]
  @valid_orientations [:portrait, :landscape]

  @type app_state :: :active | :inactive | :background | :suspended
  @type lifecycle_event :: app_state() | :memory_warning
  @type orientation :: :portrait | :landscape
  @type safe_area :: {float(), float(), float(), float()}
  @type viewport :: {number(), number()}

  @type t :: %__MODULE__{
          state: app_state(),
          orientation: orientation(),
          safe_area: safe_area(),
          keyboard_height: float(),
          memory_warnings: non_neg_integer()
        }

  defstruct state: :active,
            orientation: :portrait,
            safe_area: {0.0, 0.0, 0.0, 0.0},
            keyboard_height: 0.0,
            memory_warnings: 0

  @doc """
  Creates a new `%Vitro.Mobile.Lifecycle{}` struct from an optional keyword
  list or map of initial values.
  """
  @spec new(keyword() | map()) :: t()
  def new(opts \\ []) do
    opts_map = Map.new(opts)

    state = Map.get(opts_map, :state, :active)
    orientation = Map.get(opts_map, :orientation, :portrait)
    safe_area = Map.get(opts_map, :safe_area, {0.0, 0.0, 0.0, 0.0})
    keyboard_height = Map.get(opts_map, :keyboard_height, 0.0)
    memory_warnings = Map.get(opts_map, :memory_warnings, 0)

    validate_state!(state)
    validate_orientation!(orientation)

    if not is_integer(memory_warnings) or memory_warnings < 0 do
      raise ArgumentError, "invalid memory_warnings: #{inspect(memory_warnings)}"
    end

    %__MODULE__{state: state, memory_warnings: memory_warnings}
    |> set_orientation(orientation)
    |> set_safe_area(safe_area)
    |> set_keyboard_height(keyboard_height)
  end

  @doc """
  Transitions the lifecycle state on `:active`, `:inactive`, `:background`,
  `:suspended`, or increments the counter on `:memory_warning`.
  """
  @spec transition(t(), lifecycle_event()) :: t()
  def transition(%__MODULE__{} = lc, :memory_warning) do
    %{lc | memory_warnings: lc.memory_warnings + 1}
  end

  def transition(%__MODULE__{} = lc, next_state) when next_state in @valid_states do
    %{lc | state: next_state}
  end

  def transition(%__MODULE__{}, other) do
    raise ArgumentError, "invalid lifecycle transition: #{inspect(other)}"
  end

  @doc """
  Updates the current device orientation (`:portrait` or `:landscape`).
  """
  @spec set_orientation(t(), orientation()) :: t()
  def set_orientation(%__MODULE__{} = lc, orientation)
      when orientation in @valid_orientations do
    %{lc | orientation: orientation}
  end

  def set_orientation(%__MODULE__{}, other) do
    raise ArgumentError, "invalid orientation: #{inspect(other)}"
  end

  @doc """
  Updates the safe-area insets `{top, right, bottom, left}` as non-negative floats.
  """
  @spec set_safe_area(t(), {number(), number(), number(), number()}) :: t()
  def set_safe_area(%__MODULE__{} = lc, {top, right, bottom, left})
      when is_number(top) and is_number(right) and is_number(bottom) and is_number(left) do
    %{
      lc
      | safe_area: {
          clamp_non_neg(top),
          clamp_non_neg(right),
          clamp_non_neg(bottom),
          clamp_non_neg(left)
        }
    }
  end

  def set_safe_area(%__MODULE__{}, other) do
    raise ArgumentError, "invalid safe_area: #{inspect(other)}"
  end

  @doc """
  Updates the current software keyboard height as a non-negative float.
  """
  @spec set_keyboard_height(t(), number()) :: t()
  def set_keyboard_height(%__MODULE__{} = lc, height) when is_number(height) do
    %{lc | keyboard_height: clamp_non_neg(height)}
  end

  def set_keyboard_height(%__MODULE__{}, other) do
    raise ArgumentError, "invalid keyboard_height: #{inspect(other)}"
  end

  @doc """
  Computes the usable `{width, height}` viewport after subtracting safe-area
  insets and software keyboard height, clamped to non-negative floats.
  """
  @spec usable_viewport(t(), viewport()) :: {float(), float()}
  def usable_viewport(%__MODULE__{} = lc, {w, h}) when is_number(w) and is_number(h) do
    {top, right, bottom, left} = lc.safe_area
    usable_w = max(0.0, w * 1.0 - left - right)
    usable_h = max(0.0, h * 1.0 - top - bottom - lc.keyboard_height)
    {usable_w, usable_h}
  end

  defp clamp_non_neg(value) do
    max(0.0, value * 1.0)
  end

  defp validate_state!(state) when state in @valid_states, do: :ok

  defp validate_state!(other) do
    raise ArgumentError, "invalid lifecycle state: #{inspect(other)}"
  end

  defp validate_orientation!(orientation) when orientation in @valid_orientations, do: :ok

  defp validate_orientation!(other) do
    raise ArgumentError, "invalid orientation: #{inspect(other)}"
  end
end
