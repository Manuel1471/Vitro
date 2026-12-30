defmodule Vitro.Mobile.Gesture do
  @moduledoc """
  Pure-Elixir deterministic multi-touch gesture recognizer state machine.

  Recognizes `:tap`, `:double_tap`, `:long_press`, `:pan`, `:swipe`
  (`:left`, `:right`, `:up`, `:down`), and 2-finger `:pinch` gestures from
  discrete touch events without timers or side effects.
  """

  @type touch_id :: term()
  @type touch_event ::
          {:down, touch_id(), number(), number(), integer()}
          | {:move, touch_id(), number(), number(), integer()}
          | {:up, touch_id(), number(), number(), integer()}
          | {:cancel, touch_id()}

  @type swipe_direction :: :left | :right | :up | :down
  @type recognized_gesture ::
          {:tap, %{x: float(), y: float()}}
          | {:double_tap, %{x: float(), y: float()}}
          | {:long_press, %{x: float(), y: float(), duration_ms: non_neg_integer()}}
          | {:pan, %{dx: float(), dy: float(), x: float(), y: float()}}
          | {:swipe, %{direction: swipe_direction(), distance: float()}}
          | {:pinch, %{scale: float(), center: {float(), float()}}}

  @typep touch_state :: %{
           id: touch_id(),
           start_x: float(),
           start_y: float(),
           start_time: integer(),
           x: float(),
           y: float(),
           last_time: integer(),
           max_distance: float(),
           moved_beyond_tap: boolean(),
           multi_touch: boolean()
         }

  @type t :: %__MODULE__{
          tap_max_distance: float(),
          double_tap_ms: non_neg_integer(),
          long_press_ms: non_neg_integer(),
          swipe_min_distance: float(),
          active_touches: %{optional(touch_id()) => touch_state()},
          last_tap: nil | %{x: float(), y: float(), time_ms: integer()},
          pinch_initial_distance: nil | float()
        }

  defstruct tap_max_distance: 10.0,
            double_tap_ms: 300,
            long_press_ms: 500,
            swipe_min_distance: 40.0,
            active_touches: %{},
            last_tap: nil,
            pinch_initial_distance: nil

  @doc """
  Creates a new `%Vitro.Mobile.Gesture{}` recognizer with optional thresholds:

    * `:tap_max_distance` - maximum pointer travel for a tap/long-press (default `10.0`)
    * `:double_tap_ms` - max interval between two taps for `:double_tap` (default `300`)
    * `:long_press_ms` - min hold duration for `:long_press` (default `500`)
    * `:swipe_min_distance` - min travel distance for `:swipe` (default `40.0`)
  """
  @spec new(keyword() | map()) :: t()
  def new(opts \\ []) do
    opts_map = Map.new(opts)

    %__MODULE__{
      tap_max_distance: max(0.0, Map.get(opts_map, :tap_max_distance, 10.0) * 1.0),
      double_tap_ms: max(0, trunc(Map.get(opts_map, :double_tap_ms, 300))),
      long_press_ms: max(0, trunc(Map.get(opts_map, :long_press_ms, 500))),
      swipe_min_distance: max(0.0, Map.get(opts_map, :swipe_min_distance, 40.0) * 1.0)
    }
  end

  @doc """
  Feeds a touch event into the gesture recognizer and returns
  `{updated_recognizer, recognized_gestures}`.
  """
  @spec handle_touch(t(), touch_event()) :: {t(), [recognized_gesture()]}
  def handle_touch(%__MODULE__{} = rec, {:down, id, x, y, time_ms})
      when is_number(x) and is_number(y) and is_integer(time_ms) do
    fx = x * 1.0
    fy = y * 1.0

    touch = %{
      id: id,
      start_x: fx,
      start_y: fy,
      start_time: time_ms,
      x: fx,
      y: fy,
      last_time: time_ms,
      max_distance: 0.0,
      moved_beyond_tap: false,
      multi_touch: map_size(rec.active_touches) > 0
    }

    touches = Map.put(rec.active_touches, id, touch)

    {touches, pinch_dist} =
      if map_size(touches) >= 2 do
        marked = mark_all_multi_touch(touches)
        {marked, two_finger_distance(marked)}
      else
        {touches, nil}
      end

    {%{rec | active_touches: touches, pinch_initial_distance: pinch_dist}, []}
  end

  def handle_touch(%__MODULE__{} = rec, {:move, id, x, y, time_ms})
      when is_number(x) and is_number(y) and is_integer(time_ms) do
    case Map.fetch(rec.active_touches, id) do
      :error ->
        {rec, []}

      {:ok, touch} ->
        fx = x * 1.0
        fy = y * 1.0
        dx = fx - touch.x
        dy = fy - touch.y
        dist_from_start = distance(touch.start_x, touch.start_y, fx, fy)
        moved_beyond_tap = touch.moved_beyond_tap or dist_from_start > rec.tap_max_distance

        updated_touch = %{
          touch
          | x: fx,
            y: fy,
            last_time: time_ms,
            max_distance: max(touch.max_distance, dist_from_start),
            moved_beyond_tap: moved_beyond_tap
        }

        touches = Map.put(rec.active_touches, id, updated_touch)
        handle_move_touches(%{rec | active_touches: touches}, updated_touch, dx, dy)
    end
  end

  def handle_touch(%__MODULE__{} = rec, {:up, id, x, y, time_ms})
      when is_number(x) and is_number(y) and is_integer(time_ms) do
    case Map.pop(rec.active_touches, id) do
      {nil, _touches} ->
        {rec, []}

      {touch, remaining_touches} ->
        fx = x * 1.0
        fy = y * 1.0

        pinch_dist =
          if map_size(remaining_touches) >= 2, do: rec.pinch_initial_distance, else: nil

        rec = %{rec | active_touches: remaining_touches, pinch_initial_distance: pinch_dist}
        classify_up(rec, touch, fx, fy, time_ms)
    end
  end

  def handle_touch(%__MODULE__{} = rec, {:cancel, id}) do
    remaining = Map.delete(rec.active_touches, id)
    pinch_dist = if map_size(remaining) >= 2, do: rec.pinch_initial_distance, else: nil
    {%{rec | active_touches: remaining, pinch_initial_distance: pinch_dist}, []}
  end

  ## Private Helpers

  defp handle_move_touches(rec, _touch, _dx, _dy) when map_size(rec.active_touches) == 2 do
    [t1, t2] = two_touches(rec.active_touches)
    current_dist = distance(t1.x, t1.y, t2.x, t2.y)
    center = {(t1.x + t2.x) / 2.0, (t1.y + t2.y) / 2.0}

    {initial_dist, scale} =
      case rec.pinch_initial_distance do
        d when is_number(d) and d > 0.0 ->
          {d, current_dist / d}

        _ ->
          init = if current_dist > 0.0, do: current_dist, else: nil
          {init, 1.0}
      end

    updated_rec = %{rec | pinch_initial_distance: initial_dist}
    {updated_rec, [{:pinch, %{scale: scale, center: center}}]}
  end

  defp handle_move_touches(rec, touch, dx, dy) when map_size(rec.active_touches) == 1 do
    if touch.moved_beyond_tap and (dx != 0.0 or dy != 0.0) do
      {rec, [{:pan, %{dx: dx, dy: dy, x: touch.x, y: touch.y}}]}
    else
      {rec, []}
    end
  end

  defp handle_move_touches(rec, _touch, _dx, _dy), do: {rec, []}

  defp classify_up(rec, %{multi_touch: true}, _fx, _fy, _time_ms) do
    {rec, []}
  end

  defp classify_up(rec, touch, fx, fy, time_ms) do
    dx = fx - touch.start_x
    dy = fy - touch.start_y
    total_dist = distance(touch.start_x, touch.start_y, fx, fy)
    max_dist = max(touch.max_distance, total_dist)
    duration_ms = max(0, time_ms - touch.start_time)

    cond do
      total_dist >= rec.swipe_min_distance ->
        direction = swipe_direction(dx, dy)
        {%{rec | last_tap: nil}, [{:swipe, %{direction: direction, distance: total_dist}}]}

      not touch.moved_beyond_tap and max_dist <= rec.tap_max_distance ->
        classify_stationary_up(rec, fx, fy, time_ms, duration_ms)

      true ->
        {%{rec | last_tap: nil}, []}
    end
  end

  defp classify_stationary_up(rec, fx, fy, time_ms, duration_ms) do
    if duration_ms >= rec.long_press_ms do
      {%{rec | last_tap: nil}, [{:long_press, %{x: fx, y: fy, duration_ms: duration_ms}}]}
    else
      if double_tap?(rec, fx, fy, time_ms) do
        {%{rec | last_tap: nil}, [{:double_tap, %{x: fx, y: fy}}]}
      else
        last_tap = %{x: fx, y: fy, time_ms: time_ms}
        {%{rec | last_tap: last_tap}, [{:tap, %{x: fx, y: fy}}]}
      end
    end
  end

  defp double_tap?(%{last_tap: nil}, _fx, _fy, _time_ms), do: false

  defp double_tap?(%{last_tap: last_tap} = rec, fx, fy, time_ms) do
    elapsed = time_ms - last_tap.time_ms
    dist = distance(last_tap.x, last_tap.y, fx, fy)

    elapsed >= 0 and elapsed <= rec.double_tap_ms and
      dist <= max(rec.tap_max_distance * 2.0, 20.0)
  end

  defp swipe_direction(dx, dy) do
    if abs(dx) >= abs(dy) do
      if dx >= 0.0, do: :right, else: :left
    else
      if dy >= 0.0, do: :down, else: :up
    end
  end

  defp mark_all_multi_touch(touches) do
    Map.new(touches, fn {id, touch} -> {id, %{touch | multi_touch: true}} end)
  end

  defp two_finger_distance(touches) when map_size(touches) == 2 do
    [t1, t2] = two_touches(touches)
    distance(t1.x, t1.y, t2.x, t2.y)
  end

  defp two_finger_distance(_touches), do: nil

  defp two_touches(touches) do
    touches
    |> Map.values()
    |> Enum.sort_by(& &1.start_time)
    |> Enum.take(2)
  end

  defp distance(x1, y1, x2, y2) do
    dx = x2 - x1
    dy = y2 - y1
    :math.sqrt(dx * dx + dy * dy)
  end
end
