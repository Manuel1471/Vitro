defmodule Vitro.Canvas do
  @moduledoc """
  Zero-copy `iodata` 2D drawing command builder for Vitro's `:canvas` primitive.

  Commands are accumulated in reverse order as an `iodata` list of compact
  Big-Endian binary opcodes matching `VitroCanvasView` (macOS AppKit) and
  `VitroCanvasUIView` (iOS UIKit), then finalized with `to_binary/1`.
  """

  @op_fill_rect 0x01
  @op_fill_rounded_rect 0x02
  @op_stroke_rect 0x03
  @op_fill_circle 0x04
  @op_stroke_line 0x05
  @op_clear 0x06

  @typedoc "8-bit per channel RGBA color tuple."
  @type rgba :: {:rgba, 0..255, 0..255, 0..255, 0..255}

  @typedoc "Accumulated canvas command stream."
  @type commands :: iodata()

  defguardp is_u8(v) when is_integer(v) and v >= 0 and v <= 255

  @doc """
  Creates a new empty 2D canvas command stream.
  """
  @spec new() :: commands()
  def new, do: []

  @doc """
  Appends a `clear` command filling the canvas with `color`.
  """
  @spec clear(commands(), rgba()) :: commands()
  def clear(cmds, {:rgba, r, g, b, a})
      when is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    [<<@op_clear, r::8, g::8, b::8, a::8>> | List.wrap(cmds)]
  end

  @doc """
  Appends a `fill_rect` command at `{x, y}` with size `{w, h}` and `color`.
  """
  @spec fill_rect(commands(), number(), number(), number(), number(), rgba()) :: commands()
  def fill_rect(cmds, x, y, w, h, {:rgba, r, g, b, a})
      when is_number(x) and is_number(y) and is_number(w) and is_number(h) and
             is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    cmd =
      <<@op_fill_rect, x::float-32, y::float-32, w::float-32, h::float-32, r::8, g::8, b::8,
        a::8>>

    [cmd | List.wrap(cmds)]
  end

  @doc """
  Appends a `fill_rounded_rect` command with corner `radius` and `color`.
  """
  @spec fill_rounded_rect(commands(), number(), number(), number(), number(), number(), rgba()) ::
          commands()
  def fill_rounded_rect(cmds, x, y, w, h, radius, {:rgba, r, g, b, a})
      when is_number(x) and is_number(y) and is_number(w) and is_number(h) and
             is_number(radius) and is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    cmd =
      <<@op_fill_rounded_rect, x::float-32, y::float-32, w::float-32, h::float-32,
        radius::float-32, r::8, g::8, b::8, a::8>>

    [cmd | List.wrap(cmds)]
  end

  @doc """
  Appends a `stroke_rect` command with stroke width `line_w` and `color`.
  """
  @spec stroke_rect(commands(), number(), number(), number(), number(), number(), rgba()) ::
          commands()
  def stroke_rect(cmds, x, y, w, h, line_w, {:rgba, r, g, b, a})
      when is_number(x) and is_number(y) and is_number(w) and is_number(h) and
             is_number(line_w) and is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    cmd =
      <<@op_stroke_rect, x::float-32, y::float-32, w::float-32, h::float-32, line_w::float-32,
        r::8, g::8, b::8, a::8>>

    [cmd | List.wrap(cmds)]
  end

  @doc """
  Appends a `fill_circle` command centered at `{cx, cy}` with `radius` and `color`.
  """
  @spec fill_circle(commands(), number(), number(), number(), rgba()) :: commands()
  def fill_circle(cmds, cx, cy, radius, {:rgba, r, g, b, a})
      when is_number(cx) and is_number(cy) and is_number(radius) and
             is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    cmd =
      <<@op_fill_circle, cx::float-32, cy::float-32, radius::float-32, r::8, g::8, b::8, a::8>>

    [cmd | List.wrap(cmds)]
  end

  @doc """
  Appends a `stroke_line` command from `{x1, y1}` to `{x2, y2}` with `line_w` and `color`.
  """
  @spec stroke_line(commands(), number(), number(), number(), number(), number(), rgba()) ::
          commands()
  def stroke_line(cmds, x1, y1, x2, y2, line_w, {:rgba, r, g, b, a})
      when is_number(x1) and is_number(y1) and is_number(x2) and is_number(y2) and
             is_number(line_w) and is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    cmd =
      <<@op_stroke_line, x1::float-32, y1::float-32, x2::float-32, y2::float-32, line_w::float-32,
        r::8, g::8, b::8, a::8>>

    [cmd | List.wrap(cmds)]
  end

  @doc """
  Reverses the accumulated `iodata` command list and materializes a flat binary.
  """
  @spec to_binary(commands()) :: binary()
  def to_binary(cmds) when is_list(cmds) do
    cmds
    |> Enum.reverse()
    |> IO.iodata_to_binary()
  end

  def to_binary(cmds) when is_binary(cmds), do: cmds

  @doc """
  Formats a `background_gradient` string (`"linear:<angle>:#RRGGBBAA,#RRGGBBAA"`).
  """
  @spec gradient(number(), [rgba(), ...]) :: String.t()
  def gradient(angle_deg, [_, _ | _] = stops) when is_number(angle_deg) do
    hex_stops = Enum.map_join(stops, ",", &format_rgba_hex/1)
    "linear:#{angle_deg}:#{hex_stops}"
  end

  def gradient(angle_deg, stops) when is_number(angle_deg) and is_list(stops) do
    raise ArgumentError, "gradient/2 requires at least 2 RGBA color stops, got: #{inspect(stops)}"
  end

  defp format_rgba_hex({:rgba, r, g, b, a})
       when is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    "#" <> hex_byte(r) <> hex_byte(g) <> hex_byte(b) <> hex_byte(a)
  end

  defp format_rgba_hex(other) do
    raise ArgumentError, "invalid RGBA color stop: #{inspect(other)}"
  end

  defp hex_byte(byte) do
    byte
    |> Integer.to_string(16)
    |> String.pad_leading(2, "0")
  end
end
