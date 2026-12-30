defmodule Vitro.TextMetrics.MonospaceMeasurer do
  @moduledoc """
  Deterministic monospace text measurer for headless tests and benchmarks.
  """

  @behaviour Vitro.TextMetrics.Measurer

  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  @impl true
  @spec measure_batch([Query.t()]) :: [Result.t()]
  def measure_batch(queries) when is_list(queries) do
    Enum.map(queries, &measure_one/1)
  end

  defp measure_one(%Query{
         text: text,
         font_size: raw_font_size,
         max_width: max_width,
         line_height: raw_line_height
       }) do
    font_size = raw_font_size * 1.0
    line_height = raw_line_height * 1.0
    char_width = font_size * 0.6

    max_chars =
      if is_number(max_width) and max_width > 0 and char_width > 0 do
        max(1, trunc(max_width / char_width))
      else
        :infinity
      end

    {total_wrapped_lines, max_line_chars} =
      text
      |> String.split("\n")
      |> measure_lines(max_chars, 0, 0)

    line_count = max(1, total_wrapped_lines)
    width = if text == "", do: 0.0, else: max_line_chars * char_width
    height = line_count * font_size * line_height
    baseline = font_size * 0.8

    %Result{
      width: width,
      height: height,
      baseline: baseline,
      line_count: line_count
    }
  end

  defp measure_lines([], _max_chars, total_lines, max_line_chars) do
    {total_lines, max_line_chars}
  end

  defp measure_lines([line | rest], :infinity, total_lines, max_line_chars) do
    len = String.length(line)
    measure_lines(rest, :infinity, total_lines + 1, max(max_line_chars, len))
  end

  defp measure_lines([line | rest], max_chars, total_lines, max_line_chars) do
    len = String.length(line)

    {wrapped, line_max} =
      if len <= max_chars do
        {1, len}
      else
        {div(len + max_chars - 1, max_chars), max_chars}
      end

    measure_lines(rest, max_chars, total_lines + wrapped, max(max_line_chars, line_max))
  end
end
