defmodule CounterApp do
  @moduledoc """
  Sample Vitro Counter application demonstrating `Vitro.App`, `Vitro.Node`,
  CoreText typography, Flexbox layout, button clicks, and live text input.

  Run on macOS with:

      mix vitro.run examples/counter_app.exs --hot-reload
  """

  use Vitro.App

  alias Vitro.Node

  @impl true
  def init(_opts) do
    %{
      count: 0,
      label: ""
    }
  end

  @impl true
  def render(state) do
    title_text =
      if state.label == "" do
        "Vitro Counter"
      else
        "Vitro Counter — #{state.label}"
      end

    Node.window(
      [
        key: :root_window,
        title: title_text,
        width: 480,
        height: 320,
        padding: 24,
        gap: 18,
        direction: :column,
        align: :center,
        justify: :center,
        background_color: {:rgba, 245, 247, 250, 255}
      ],
      [
        Node.text("Vitro on macOS",
          key: :heading,
          font_size: 20,
          font_weight: :semibold,
          color: {:rgba, 30, 35, 45, 255}
        ),
        Node.text("Count: #{state.count}",
          key: :count_label,
          font_size: 36,
          font_weight: :bold,
          color: {:rgba, 37, 99, 235, 255}
        ),
        Node.view(
          [
            key: :button_row,
            direction: :row,
            gap: 16,
            align: :center,
            justify: :center
          ],
          [
            button(
              :dec_btn,
              "-",
              :decrement,
              {:rgba, 226, 232, 240, 255},
              {:rgba, 15, 23, 42, 255}
            ),
            button(
              :inc_btn,
              "+",
              :increment,
              {:rgba, 37, 99, 235, 255},
              {:rgba, 255, 255, 255, 255}
            )
          ]
        ),
        Node.text_input(
          key: :label_input,
          value: state.label,
          placeholder: "Optional window label...",
          width: 260,
          height: 36,
          padding: 8,
          font_size: 14,
          color: {:rgba, 15, 23, 42, 255},
          placeholder_color: {:rgba, 148, 163, 184, 255},
          background_color: {:rgba, 255, 255, 255, 255},
          border_color: {:rgba, 203, 213, 225, 255},
          border_width: 1,
          border_radius: 6,
          on_change: :label_changed
        )
      ]
    )
  end

  @impl true
  def handle_event(:increment, _event, state) do
    %{state | count: state.count + 1}
  end

  def handle_event(:decrement, _event, state) do
    %{state | count: state.count - 1}
  end

  def handle_event(:label_changed, %{data: %{text: text}}, state) do
    %{state | label: text}
  end

  def handle_event(_tag, _event, state), do: state

  defp button(key, label, on_click, bg_color, text_color) do
    Node.view(
      [
        key: key,
        width: 72,
        height: 44,
        align: :center,
        justify: :center,
        background_color: bg_color,
        border_radius: 8,
        on_click: on_click
      ],
      [
        Node.text(label,
          key: {key, :label},
          font_size: 22,
          font_weight: :bold,
          color: text_color
        )
      ]
    )
  end
end
