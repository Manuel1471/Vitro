defmodule Vitro.Animation do
  @moduledoc """
  Deterministic pure-Elixir animation math for 60/120 Hz UI updates.

  Provides standard and cubic-bezier easing curves, numeric and RGBA color
  linear interpolation, finite-duration `Vitro.Animation.Tween` timelines, and
  numerically stable semi-implicit Euler `Vitro.Animation.Spring` physics.
  """

  @typedoc "Supported easing curve specification."
  @type curve ::
          :linear
          | :ease_in
          | :ease_out
          | :ease_in_out
          | :ease_in_cubic
          | :ease_out_cubic
          | {:cubic_bezier, number(), number(), number(), number()}

  @typedoc "8-bit per channel RGBA color tuple."
  @type rgba :: {:rgba, 0..255, 0..255, 0..255, 0..255}

  defmodule Tween do
    @moduledoc """
    Finite-duration eased interpolation timeline.
    """

    alias Vitro.Animation

    defstruct [:from, :to, duration_ms: 300.0, elapsed_ms: 0.0, curve: :linear]

    @type t :: %__MODULE__{
            from: number() | Animation.rgba(),
            to: number() | Animation.rgba(),
            duration_ms: float(),
            elapsed_ms: float(),
            curve: Animation.curve()
          }

    @doc """
    Creates a new `%Vitro.Animation.Tween{}`.
    """
    @spec tween(
            number() | Animation.rgba(),
            number() | Animation.rgba(),
            number(),
            Animation.curve()
          ) ::
            t()
    def tween(from, to, duration_ms, curve \\ :linear) when is_number(duration_ms) do
      %__MODULE__{
        from: from,
        to: to,
        duration_ms: max(0.0, duration_ms * 1.0),
        elapsed_ms: 0.0,
        curve: curve
      }
    end

    @doc """
    Advances the tween by `dt_ms` milliseconds, clamping at `duration_ms`.
    """
    @spec step(t(), number()) :: t()
    def step(%__MODULE__{} = tw, dt_ms) when is_number(dt_ms) do
      dt = max(0.0, dt_ms * 1.0)
      %{tw | elapsed_ms: min(tw.duration_ms, tw.elapsed_ms + dt)}
    end

    @doc """
    Evaluates the current interpolated value of the tween.
    """
    @spec value(t()) :: float() | Animation.rgba()
    def value(%__MODULE__{duration_ms: d, from: from, to: to, curve: curve}) when d <= 0.0 do
      Animation.lerp(from, to, Animation.ease(curve, 1.0))
    end

    def value(%__MODULE__{from: from, to: to, duration_ms: d, elapsed_ms: e, curve: curve}) do
      t = e / d
      Animation.lerp(from, to, Animation.ease(curve, t))
    end

    @doc """
    Returns `true` once the tween has reached or exceeded its duration.
    """
    @spec done?(t()) :: boolean()
    def done?(%__MODULE__{elapsed_ms: e, duration_ms: d}), do: e >= d
  end

  defmodule Spring do
    @moduledoc """
    Semi-implicit Euler damped harmonic spring physics solver.

    Sub-steps large frame deltas to stay numerically stable across dropped
    frames at 60 Hz, 120 Hz, or arbitrary step intervals.
    """

    @max_substep_sec 1.0 / 120.0

    defstruct position: 0.0,
              velocity: 0.0,
              target: 0.0,
              stiffness: 180.0,
              damping: 20.0,
              mass: 1.0,
              precision: 0.01

    @type t :: %__MODULE__{
            position: float(),
            velocity: float(),
            target: float(),
            stiffness: float(),
            damping: float(),
            mass: float(),
            precision: float()
          }

    @doc """
    Creates a new `%Vitro.Animation.Spring{}`.

    Accepts an initial `position` and keyword options (`:target`, `:velocity`,
    `:stiffness`, `:damping`, `:mass`, `:precision`).
    """
    @spec spring(number(), keyword() | map()) :: t()
    def spring(position \\ 0.0, opts \\ [])

    def spring(position, opts) when is_number(position) and (is_list(opts) or is_map(opts)) do
      opts_map = Map.new(opts)

      {pos, target} =
        if Map.has_key?(opts_map, :position) and not Map.has_key?(opts_map, :target) do
          {opts_map.position * 1.0, position * 1.0}
        else
          {position * 1.0, Map.get(opts_map, :target, position) * 1.0}
        end

      %__MODULE__{
        position: pos,
        velocity: Map.get(opts_map, :velocity, 0.0) * 1.0,
        target: target,
        stiffness: max(0.0, Map.get(opts_map, :stiffness, 180.0) * 1.0),
        damping: max(0.0, Map.get(opts_map, :damping, 20.0) * 1.0),
        mass: max(1.0e-4, Map.get(opts_map, :mass, 1.0) * 1.0),
        precision: max(1.0e-6, Map.get(opts_map, :precision, 0.01) * 1.0)
      }
    end

    def spring(position, target) when is_number(position) and is_number(target) do
      spring(position, target: target)
    end

    @doc """
    Advances the spring simulation by `dt_ms` milliseconds using sub-stepped
    semi-implicit Euler integration.
    """
    @spec step(t(), number()) :: t()
    def step(%__MODULE__{} = s, dt_ms) when is_number(dt_ms) do
      dt_sec = max(0.0, dt_ms * 1.0) / 1000.0

      cond do
        dt_sec <= 0.0 ->
          s

        settled?(s) ->
          %{s | position: s.target, velocity: 0.0}

        true ->
          {new_pos, new_vel} = integrate(s.position, s.velocity, s, dt_sec)

          if abs(new_pos - s.target) <= s.precision and abs(new_vel) <= s.precision do
            %{s | position: s.target, velocity: 0.0}
          else
            %{s | position: new_pos, velocity: new_vel}
          end
      end
    end

    @doc """
    Returns `true` when both displacement from `:target` and `:velocity` are
    within `:precision`.
    """
    @spec settled?(t()) :: boolean()
    def settled?(%__MODULE__{position: p, target: t, velocity: v, precision: eps}) do
      abs(p - t) <= eps and abs(v) <= eps
    end

    defp integrate(pos, vel, _s, remaining) when remaining <= 1.0e-9 do
      {pos, vel}
    end

    defp integrate(pos, vel, s, remaining) do
      h = min(remaining, @max_substep_sec)
      displacement = pos - s.target
      accel = (-s.stiffness * displacement - s.damping * vel) / s.mass
      next_vel = vel + accel * h
      next_pos = pos + next_vel * h
      integrate(next_pos, next_vel, s, remaining - h)
    end
  end

  @doc """
  Evaluates easing `curve` at progress `t` (clamped to `0.0..1.0`).
  """
  @spec ease(curve(), number()) :: float()
  def ease(curve, t) when is_number(t) do
    clamped = (t * 1.0) |> max(0.0) |> min(1.0)
    eval_curve(curve, clamped)
  end

  @doc """
  Linearly interpolates between numbers or `{:rgba, r, g, b, a}` colors.
  """
  @spec lerp(number(), number(), number()) :: float()
  @spec lerp(rgba(), rgba(), number()) :: rgba()
  def lerp(from, to, t) when is_number(from) and is_number(to) and is_number(t) do
    from + (to - from) * (t * 1.0)
  end

  def lerp({:rgba, r1, g1, b1, a1}, {:rgba, r2, g2, b2, a2}, t) when is_number(t) do
    tf = t * 1.0

    {:rgba, clamp_u8(round(r1 + (r2 - r1) * tf)), clamp_u8(round(g1 + (g2 - g1) * tf)),
     clamp_u8(round(b1 + (b2 - b1) * tf)), clamp_u8(round(a1 + (a2 - a1) * tf))}
  end

  @doc """
  Constructs a `%Vitro.Animation.Tween{}`.
  """
  @spec tween(number() | rgba(), number() | rgba(), number(), curve()) :: Tween.t()
  defdelegate tween(from, to, duration_ms, curve \\ :linear), to: Tween

  @doc """
  Constructs a `%Vitro.Animation.Spring{}`.
  """
  @spec spring(number(), keyword() | map()) :: Spring.t()
  defdelegate spring(position \\ 0.0, opts \\ []), to: Spring

  # --- Easing Curve Implementations ---

  defp eval_curve(:linear, t), do: t
  defp eval_curve(:ease_in, t), do: t * t
  defp eval_curve(:ease_out, t), do: 1.0 - (1.0 - t) * (1.0 - t)

  defp eval_curve(:ease_in_out, t) do
    if t < 0.5 do
      2.0 * t * t
    else
      inv = -2.0 * t + 2.0
      1.0 - inv * inv / 2.0
    end
  end

  defp eval_curve(:ease_in_cubic, t), do: t * t * t

  defp eval_curve(:ease_out_cubic, t) do
    inv = 1.0 - t
    1.0 - inv * inv * inv
  end

  defp eval_curve({:cubic_bezier, _x1, _y1, _x2, _y2}, t) when t <= 0.0, do: 0.0
  defp eval_curve({:cubic_bezier, _x1, _y1, _x2, _y2}, t) when t >= 1.0, do: 1.0

  defp eval_curve({:cubic_bezier, x1, y1, x2, y2}, t) do
    u = solve_bezier_x(t, x1 * 1.0, x2 * 1.0)
    sample_bezier(u, y1 * 1.0, y2 * 1.0)
  end

  defp solve_bezier_x(target_x, x1, x2) do
    # Newton-Raphson with guaranteed bisection bracket [lo, hi]
    solve_bezier_loop(target_x, x1, x2, target_x, 0.0, 1.0, 20)
  end

  defp solve_bezier_loop(_target_x, _x1, _x2, u, _lo, _hi, 0), do: u

  defp solve_bezier_loop(target_x, x1, x2, u, lo, hi, iters) do
    x = sample_bezier(u, x1, x2)
    err = x - target_x

    if abs(err) < 1.0e-7 do
      u
    else
      {next_lo, next_hi} = if err < 0.0, do: {u, hi}, else: {lo, u}
      dx = sample_bezier_derivative(u, x1, x2)

      newton_u =
        if abs(dx) > 1.0e-6 do
          u - err / dx
        else
          -1.0
        end

      next_u =
        if newton_u > next_lo and newton_u < next_hi do
          newton_u
        else
          (next_lo + next_hi) * 0.5
        end

      solve_bezier_loop(target_x, x1, x2, next_u, next_lo, next_hi, iters - 1)
    end
  end

  defp sample_bezier(u, p1, p2) do
    c = 3.0 * p1
    b = 3.0 * (p2 - p1) - c
    a = 1.0 - c - b
    ((a * u + b) * u + c) * u
  end

  defp sample_bezier_derivative(u, p1, p2) do
    c = 3.0 * p1
    b = 3.0 * (p2 - p1) - c
    a = 1.0 - c - b
    (3.0 * a * u + 2.0 * b) * u + c
  end

  defp clamp_u8(val) when val < 0, do: 0
  defp clamp_u8(val) when val > 255, do: 255
  defp clamp_u8(val), do: val
end
