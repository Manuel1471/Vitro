defmodule Vitro.DevTools.Overlay do
  @moduledoc """
  Live floating or docked DevTools overlay widget for Vitro applications.

  Renders frame profiler latency statistics (`avg_ms`, `p50_ms`, `p95_ms`,
  `max_ms`, and 8ms budget overruns), live BEAM VM telemetry (total memory in
  MB, active processes, ETS tables), an optional structured ASCII node tree
  preview from `Vitro.DevTools.Inspector`, and a close/toggle control.
  """

  alias Vitro.DevTools.Inspector
  alias Vitro.DevTools.Profiler
  alias Vitro.Node
  alias Vitro.Theme
  alias Vitro.UI
  alias Vitro.Widgets

  @default_width 340.0
  @default_top 12.0
  @default_right 12.0
  @default_max_tree_lines 12

  @doc """
  Renders the DevTools overlay panel as a `%Vitro.Node{}` tree.

  Options:
  - `:profiler` - `%Vitro.DevTools.Profiler{}` (defaults to empty `Profiler.new/0`)
  - `:reconciler_state` - optional `%Vitro.Reconciler.State{}` for tree preview
  - `:layout_state` - optional `%Vitro.Layout.State{}` for node frame boxes
  - `:on_close` - event tag emitted by the close/toggle button
  - `:mode` - `:floating` (default, `:absolute` top-right overlay) or `:docked`
  - `:top` - top offset in points when `mode: :floating` (default `12.0`)
  - `:right` - right offset in points when `mode: :floating` (default `12.0`)
  - `:width` - panel width in points (default `340.0`)
  - `:max_tree_lines` - max lines shown in ASCII node preview (default `12`)
  - `:theme` - `%Vitro.Theme{}` (defaults to `Vitro.Theme.dark/0`)
  - `:key` - reconciliation key (default `:devtools_overlay`)
  """
  @spec render(keyword() | map()) :: Node.t()
  def render(opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    profiler = Map.get(opts, :profiler) || Profiler.new()
    summary = Profiler.summary(profiler)

    reconciler_state = Map.get(opts, :reconciler_state)
    layout_state = Map.get(opts, :layout_state)
    on_close = Map.get(opts, :on_close)
    mode = Map.get(opts, :mode, :floating)
    top = float_opt(opts, :top, @default_top)
    right = float_opt(opts, :right, @default_right)
    width = float_opt(opts, :width, @default_width)
    max_tree_lines = Map.get(opts, :max_tree_lines, @default_max_tree_lines)
    overlay_key = Map.get(opts, :key, :devtools_overlay)

    memory_mb = Float.round(:erlang.memory(:total) / 1_048_576, 2)
    proc_count = length(Process.list())
    ets_count = length(:ets.all())

    budget_variant =
      cond do
        summary.count == 0 -> :secondary
        summary.over_budget_8ms == 0 -> :success
        summary.p95_ms <= 8.0 -> :warning
        true -> :danger
      end

    header =
      UI.row(
        [
          key: {overlay_key, :header},
          justify: :space_between,
          align: :center,
          gap: Theme.space(theme, :sm)
        ],
        [
          UI.row([align: :center, gap: Theme.space(theme, :sm)], [
            UI.text("Vitro DevTools",
              color: Theme.color(theme, :text),
              font_size: Theme.font_size(theme, :md),
              font_weight: :bold
            ),
            Widgets.badge("#{summary.count}f",
              variant: budget_variant,
              theme: theme,
              key: {overlay_key, :frames_badge}
            )
          ]),
          close_button(on_close, theme, overlay_key)
        ]
      )

    profiler_section =
      UI.column(
        [
          key: {overlay_key, :profiler},
          padding: Theme.space(theme, :sm),
          gap: Theme.space(theme, :xs),
          background_color: Theme.color(theme, :background),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :md)
        ],
        [
          UI.text("FRAME PROFILER",
            color: Theme.color(theme, :text_muted),
            font_size: Theme.font_size(theme, :xs),
            font_weight: :semibold
          ),
          metric_row("avg / p50", "#{fmt_ms(summary.avg_ms)} / #{fmt_ms(summary.p50_ms)}", theme),
          metric_row("p95 / max", "#{fmt_ms(summary.p95_ms)} / #{fmt_ms(summary.max_ms)}", theme),
          metric_row(
            "> 8ms budget",
            "#{summary.over_budget_8ms} / #{summary.count} frames",
            theme
          )
        ]
      )

    beam_section =
      UI.column(
        [
          key: {overlay_key, :beam},
          padding: Theme.space(theme, :sm),
          gap: Theme.space(theme, :xs),
          background_color: Theme.color(theme, :background),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :md)
        ],
        [
          UI.text("BEAM TELEMETRY",
            color: Theme.color(theme, :text_muted),
            font_size: Theme.font_size(theme, :xs),
            font_weight: :semibold
          ),
          metric_row("Memory", "#{memory_mb} MB", theme),
          metric_row("Processes", Integer.to_string(proc_count), theme),
          metric_row("ETS Tables", Integer.to_string(ets_count), theme)
        ]
      )

    tree_sections =
      if reconciler_state != nil do
        preview =
          reconciler_state
          |> Inspector.format_tree(layout_state)
          |> truncate_lines(max_tree_lines)

        [
          UI.column(
            [
              key: {overlay_key, :tree},
              padding: Theme.space(theme, :sm),
              gap: Theme.space(theme, :xs),
              background_color: Theme.color(theme, :background),
              border_color: Theme.color(theme, :border),
              border_width: 1.0,
              border_radius: Theme.radius(theme, :md)
            ],
            [
              UI.text("NODE TREE",
                color: Theme.color(theme, :text_muted),
                font_size: Theme.font_size(theme, :xs),
                font_weight: :semibold
              ),
              UI.text(preview,
                color: Theme.color(theme, :text),
                font_family: "monospace",
                font_size: Theme.font_size(theme, :xs)
              )
            ]
          )
        ]
      else
        []
      end

    positioning_defaults =
      case mode do
        :docked ->
          %{position: :relative}

        _ ->
          %{
            position: :absolute,
            top: top,
            right: right,
            z_index: 2000
          }
      end

    container_opts =
      opts
      |> Map.drop([
        :profiler,
        :reconciler_state,
        :layout_state,
        :on_close,
        :mode,
        :top,
        :right,
        :width,
        :max_tree_lines,
        :theme
      ])
      |> merge_defaults(
        Map.merge(positioning_defaults, %{
          key: overlay_key,
          width: width,
          padding: Theme.space(theme, :md),
          gap: Theme.space(theme, :sm),
          background_color: Theme.color(theme, :surface),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :lg)
        })
      )

    UI.column(
      container_opts,
      [header, profiler_section, beam_section | tree_sections]
    )
  end

  # --- Private Helpers ---

  defp close_button(nil, theme, overlay_key) do
    Widgets.button("✕",
      key: {overlay_key, :close},
      variant: :ghost,
      theme: theme,
      padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)}
    )
  end

  defp close_button(on_close, theme, overlay_key) do
    Widgets.button("✕",
      key: {overlay_key, :close},
      variant: :ghost,
      on_click: on_close,
      theme: theme,
      padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)}
    )
  end

  defp metric_row(label, value, theme) do
    UI.row([justify: :space_between, align: :center], [
      UI.text(label,
        color: Theme.color(theme, :text_muted),
        font_size: Theme.font_size(theme, :xs)
      ),
      UI.text(value,
        color: Theme.color(theme, :text),
        font_family: "monospace",
        font_size: Theme.font_size(theme, :xs),
        font_weight: :semibold,
        min_width: 130.0,
        align: :right,
        max_lines: 1,
        flex_shrink: 0.0
      )
    ])
  end

  defp truncate_lines(text, max_lines) when is_integer(max_lines) and max_lines > 0 do
    lines = String.split(text, "\n")

    if length(lines) <= max_lines do
      text
    else
      kept = Enum.take(lines, max_lines)
      remaining = length(lines) - max_lines
      Enum.join(kept, "\n") <> "\n... (+#{remaining} more)"
    end
  end

  defp truncate_lines(text, _), do: text

  defp fmt_ms(ms) when is_number(ms) do
    :erlang.float_to_binary(ms * 1.0, decimals: 2) <> "ms"
  end

  defp get_theme(opts) do
    case Map.get(opts, :theme) do
      %Theme{} = theme -> theme
      _ -> Theme.dark()
    end
  end

  defp to_map(opts) when is_map(opts), do: opts
  defp to_map(opts) when is_list(opts), do: Map.new(opts)

  defp float_opt(opts, key, default) do
    case Map.get(opts, key) do
      nil -> default
      val -> val * 1.0
    end
  end

  defp merge_defaults(opts, defaults), do: Map.merge(defaults, opts)
end
