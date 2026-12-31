defmodule Vitro.Widgets do
  @moduledoc """
  Theme-aware pure-Elixir widget kit composed strictly over `Vitro.UI` and
  Vitro's 7 base primitives.

  Every widget accepts an optional `:theme` option (defaulting to
  `Vitro.Theme.light/0`) and returns a `%Vitro.Node{}` tree whose visual values
  and property names are 100% compatible with `Vitro.Layout`, `Vitro.Reconciler`,
  and `Vitro.Protocol`.
  """

  alias Vitro.Accessibility
  alias Vitro.Node
  alias Vitro.Theme
  alias Vitro.UI

  @transparent {:rgba, 0, 0, 0, 0}

  @doc """
  Renders a clickable button.

  Options:
  - `:variant` - `:primary | :secondary | :danger | :ghost` (default `:primary`)
  - `:on_click` - event tag dispatched on click (ignored when `:disabled` is `true`)
  - `:disabled` - boolean (default `false`)
  - `:theme` - `%Vitro.Theme{}` (default `Vitro.Theme.light/0`)
  - `:key` - optional reconciliation key
  """
  @spec button(String.t(), keyword() | map()) :: Node.t()
  def button(label, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    variant = Map.get(opts, :variant, :primary)
    disabled? = Map.get(opts, :disabled, false)
    {bg, fg, border_color, border_width} = button_colors(theme, variant)

    defaults = %{
      padding: {Theme.space(theme, :sm), Theme.space(theme, :lg)},
      align: :center,
      justify: :center,
      background_color: bg,
      border_color: border_color,
      border_width: border_width,
      border_radius: Theme.radius(theme, :md),
      opacity: if(disabled?, do: 0.55, else: 1.0),
      a11y_role: :button,
      a11y_label: label
    }

    container_opts =
      opts
      |> drop_widget_opts([:variant, :disabled, :on_click])
      |> merge_defaults(defaults)
      |> maybe_put_event(:on_click, if(disabled?, do: nil, else: Map.get(opts, :on_click)))

    UI.row(container_opts, [
      UI.text(label,
        color: fg,
        font_size: Theme.font_size(theme, :md),
        font_weight: :semibold,
        align: :center
      )
    ])
  end

  @doc """
  Renders a checkbox control with an optional label.

  Options: `:label`, `:on_change`, `:disabled`, `:theme`, `:key`.
  """
  @spec checkbox(boolean(), keyword() | map()) :: Node.t()
  def checkbox(checked?, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    disabled? = Map.get(opts, :disabled, false)
    label = Map.get(opts, :label)

    click_tag =
      if(disabled?, do: nil, else: Map.get(opts, :on_change) || Map.get(opts, :on_click))

    indicator_bg =
      if checked?, do: Theme.color(theme, :primary), else: Theme.color(theme, :surface)

    indicator_border =
      if checked?, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)

    indicator =
      UI.box(
        [
          width: 18.0,
          height: 18.0,
          align: :center,
          justify: :center,
          border_radius: Theme.radius(theme, :sm),
          border_width: 1.5,
          border_color: indicator_border,
          background_color: indicator_bg
        ],
        if(checked?,
          do: [
            UI.text("✓",
              color: Theme.color(theme, :primary_text),
              font_size: Theme.font_size(theme, :sm),
              font_weight: :bold,
              align: :center
            )
          ],
          else: []
        )
      )

    children =
      if is_binary(label) do
        [
          indicator,
          UI.text(label,
            color: Theme.color(theme, :text),
            font_size: Theme.font_size(theme, :md)
          )
        ]
      else
        [indicator]
      end

    container_opts =
      opts
      |> drop_widget_opts([:label, :on_change, :on_click, :disabled])
      |> merge_defaults(%{
        gap: Theme.space(theme, :sm),
        align: :center,
        opacity: if(disabled?, do: 0.55, else: 1.0)
      })
      |> maybe_put_event(:on_click, click_tag)

    UI.row(container_opts, children)
  end

  @doc """
  Renders a toggle switch with an optional label.

  Options: `:label`, `:on_change`, `:disabled`, `:theme`, `:key`.
  """
  @spec switch(boolean(), keyword() | map()) :: Node.t()
  def switch(on?, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    disabled? = Map.get(opts, :disabled, false)
    label = Map.get(opts, :label)

    click_tag =
      if(disabled?, do: nil, else: Map.get(opts, :on_change) || Map.get(opts, :on_click))

    track_bg =
      if on?, do: Theme.color(theme, :primary), else: Theme.color(theme, :surface_alt)

    track_border =
      if on?, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)

    thumb_bg =
      if on?, do: Theme.color(theme, :primary_text), else: Theme.color(theme, :surface)

    track =
      UI.row(
        [
          width: 40.0,
          height: 22.0,
          padding: 2.0,
          border_radius: 11.0,
          align: :center,
          justify: if(on?, do: :end, else: :start),
          background_color: track_bg,
          border_width: 1.0,
          border_color: track_border
        ],
        [
          UI.box(
            width: 16.0,
            height: 16.0,
            border_radius: 8.0,
            background_color: thumb_bg,
            border_width: if(on?, do: 0.0, else: 1.0),
            border_color: Theme.color(theme, :border)
          )
        ]
      )

    children =
      if is_binary(label) do
        [
          track,
          UI.text(label,
            color: Theme.color(theme, :text),
            font_size: Theme.font_size(theme, :md)
          )
        ]
      else
        [track]
      end

    container_opts =
      opts
      |> drop_widget_opts([:label, :on_change, :on_click, :disabled])
      |> merge_defaults(%{
        gap: Theme.space(theme, :sm),
        align: :center,
        opacity: if(disabled?, do: 0.55, else: 1.0)
      })
      |> maybe_put_event(:on_click, click_tag)

    UI.row(container_opts, children)
  end

  @doc """
  Renders a radio button with an optional label.

  Options: `:label`, `:on_select`, `:disabled`, `:theme`, `:key`.
  """
  @spec radio(boolean(), keyword() | map()) :: Node.t()
  def radio(selected?, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    disabled? = Map.get(opts, :disabled, false)
    label = Map.get(opts, :label)

    click_tag =
      if(disabled?, do: nil, else: Map.get(opts, :on_select) || Map.get(opts, :on_click))

    outer_border =
      if selected?, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)

    circle =
      UI.box(
        [
          width: 18.0,
          height: 18.0,
          border_radius: 9.0,
          border_width: 2.0,
          border_color: outer_border,
          background_color: Theme.color(theme, :surface),
          align: :center,
          justify: :center
        ],
        if(selected?,
          do: [
            UI.box(
              width: 8.0,
              height: 8.0,
              border_radius: 4.0,
              background_color: Theme.color(theme, :primary)
            )
          ],
          else: []
        )
      )

    children =
      if is_binary(label) do
        [
          circle,
          UI.text(label,
            color: Theme.color(theme, :text),
            font_size: Theme.font_size(theme, :md)
          )
        ]
      else
        [circle]
      end

    container_opts =
      opts
      |> drop_widget_opts([:label, :on_select, :on_click, :disabled])
      |> merge_defaults(%{
        gap: Theme.space(theme, :sm),
        align: :center,
        opacity: if(disabled?, do: 0.55, else: 1.0)
      })
      |> maybe_put_event(:on_click, click_tag)

    UI.row(container_opts, children)
  end

  @doc """
  Renders a horizontal range slider composed over a track and thumb.

  Options: `:min` (default `0.0`), `:max` (default `100.0`), `:width` (default `200.0`),
  `:on_change`, `:disabled`, `:theme`, `:key`.
  """
  @spec slider(number(), keyword() | map()) :: Node.t()
  def slider(value, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    min_val = Map.get(opts, :min, 0.0) * 1.0
    max_val = Map.get(opts, :max, 100.0) * 1.0
    width = Map.get(opts, :width, 200.0) * 1.0
    disabled? = Map.get(opts, :disabled, false)

    click_tag =
      if(disabled?, do: nil, else: Map.get(opts, :on_change) || Map.get(opts, :on_click))

    span = max_val - min_val
    ratio = if span > 0.0, do: clamp((value * 1.0 - min_val) / span, 0.0, 1.0), else: 0.0

    container_h = 20.0
    track_h = 6.0
    thumb_size = 16.0
    track_top = (container_h - track_h) / 2.0
    thumb_top = (container_h - thumb_size) / 2.0
    fill_w = ratio * width
    thumb_left = clamp(ratio * max(0.0, width - thumb_size), 0.0, max(0.0, width - thumb_size))

    container_opts =
      opts
      |> drop_widget_opts([:min, :max, :on_change, :on_click, :disabled])
      |> merge_defaults(%{
        width: width,
        height: container_h,
        opacity: if(disabled?, do: 0.55, else: 1.0)
      })
      |> maybe_put_event(:on_click, click_tag)

    UI.stack(container_opts, [
      UI.box(
        position: :absolute,
        top: track_top,
        left: 0.0,
        width: width,
        height: track_h,
        border_radius: track_h / 2.0,
        background_color: Theme.color(theme, :surface_alt),
        border_width: 1.0,
        border_color: Theme.color(theme, :border)
      ),
      UI.box(
        position: :absolute,
        top: track_top,
        left: 0.0,
        width: fill_w,
        height: track_h,
        border_radius: track_h / 2.0,
        background_color: Theme.color(theme, :primary)
      ),
      UI.box(
        position: :absolute,
        top: thumb_top,
        left: thumb_left,
        width: thumb_size,
        height: thumb_size,
        border_radius: thumb_size / 2.0,
        background_color: Theme.color(theme, :surface),
        border_width: 2.0,
        border_color: Theme.color(theme, :primary)
      )
    ])
  end

  @doc """
  Renders a horizontal progress bar.

  Options: `:max` (default `1.0`), `:width` (default `200.0`), `:height` (default `8.0`),
  `:variant` (`:primary | :success | :warning | :danger`), `:theme`, `:key`.
  """
  @spec progress(number(), keyword() | map()) :: Node.t()
  def progress(value, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    max_val = Map.get(opts, :max, 1.0) * 1.0
    width = Map.get(opts, :width, 200.0) * 1.0
    height = Map.get(opts, :height, 8.0) * 1.0
    variant = Map.get(opts, :variant, :primary)

    ratio = if max_val > 0.0, do: clamp(value * 1.0 / max_val, 0.0, 1.0), else: 0.0
    fill_w = ratio * width
    radius = height / 2.0

    fill_color =
      case variant do
        :success -> Theme.color(theme, :success)
        :warning -> Theme.color(theme, :warning)
        :danger -> Theme.color(theme, :danger)
        _ -> Theme.color(theme, :primary)
      end

    container_opts =
      opts
      |> drop_widget_opts([:max, :variant])
      |> merge_defaults(%{
        width: width,
        height: height,
        border_radius: radius,
        background_color: Theme.color(theme, :surface_alt),
        clip: true
      })

    UI.row(container_opts, [
      UI.box(
        width: fill_w,
        height: height,
        border_radius: radius,
        background_color: fill_color
      )
    ])
  end

  @doc """
  Renders a compact pill badge.

  Options: `:variant` (`:primary | :secondary | :danger | :success | :warning`), `:theme`, `:key`.
  """
  @spec badge(String.t(), keyword() | map()) :: Node.t()
  def badge(label, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    variant = Map.get(opts, :variant, :primary)
    {bg, fg} = badge_colors(theme, variant)

    container_opts =
      opts
      |> drop_widget_opts([:variant])
      |> merge_defaults(%{
        padding: {2.0, Theme.space(theme, :sm)},
        border_radius: Theme.radius(theme, :full),
        background_color: bg,
        align: :center,
        justify: :center
      })

    UI.row(container_opts, [
      UI.text(label,
        color: fg,
        font_size: Theme.font_size(theme, :xs),
        font_weight: :semibold,
        align: :center
      )
    ])
  end

  @doc """
  Renders an elevated surface card container with padding, border, and corner radius.
  """
  @spec card(keyword() | map() | [Node.t()], [Node.t()] | Node.t()) :: Node.t()
  def card(opts_or_children \\ [], children \\ []) do
    {raw_opts, kids} = split_container_args(opts_or_children, children)
    opts = to_map(raw_opts)
    theme = get_theme(opts)

    container_opts =
      opts
      |> drop_widget_opts([])
      |> merge_defaults(%{
        direction: :column,
        padding: Theme.space(theme, :lg),
        gap: Theme.space(theme, :sm),
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :lg)
      })

    UI.box(container_opts, kids)
  end

  @doc """
  Renders a hairline horizontal or vertical divider.

  Options: `:orientation` (`:horizontal | :vertical`, default `:horizontal`),
  `:thickness` (default `1.0`), `:theme`, `:key`.
  """
  @spec divider(keyword() | map()) :: Node.t()
  def divider(opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    orientation = Map.get(opts, :orientation, :horizontal)
    thickness = Map.get(opts, :thickness, 1.0) * 1.0

    defaults =
      case orientation do
        :vertical ->
          %{
            width: thickness,
            height: {:percent, 100.0},
            flex_shrink: 0.0,
            background_color: Theme.color(theme, :border)
          }

        _ ->
          %{
            width: {:percent, 100.0},
            height: thickness,
            flex_shrink: 0.0,
            background_color: Theme.color(theme, :border)
          }
      end

    container_opts =
      opts
      |> drop_widget_opts([:orientation, :thickness])
      |> merge_defaults(defaults)

    UI.box(container_opts)
  end

  @doc """
  Renders a segmented tab bar from `items` (`[{id, label}]`) with `active_id` highlighted.

  Options: `:on_select` (atom/term producing `{tag, id}` or 1-arity `fn id -> tag end`),
  `:theme`, `:key`.
  """
  @spec tabs([{term(), String.t()}], term(), keyword() | map()) :: Node.t()
  def tabs(items, active_id, opts \\ []) when is_list(items) do
    opts = to_map(opts)
    theme = get_theme(opts)
    on_select = Map.get(opts, :on_select)

    tab_nodes =
      Enum.map(items, fn {id, label} ->
        active? = id == active_id

        tab_opts =
          %{
            key: {:tab, id},
            padding: {Theme.space(theme, :sm), Theme.space(theme, :md)},
            border_radius: Theme.radius(theme, :sm),
            align: :center,
            justify: :center,
            background_color: if(active?, do: Theme.color(theme, :surface), else: @transparent)
          }
          |> maybe_put_event(:on_click, resolve_item_callback(on_select, id))

        UI.box(tab_opts, [
          UI.text(label,
            color:
              if(active?, do: Theme.color(theme, :text), else: Theme.color(theme, :text_muted)),
            font_size: Theme.font_size(theme, :md),
            font_weight: if(active?, do: :semibold, else: :regular),
            align: :center
          )
        ])
      end)

    container_opts =
      opts
      |> drop_widget_opts([:on_select])
      |> merge_defaults(%{
        gap: Theme.space(theme, :xs),
        padding: Theme.space(theme, :xs),
        background_color: Theme.color(theme, :surface_alt),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :md),
        align: :center
      })

    UI.row(container_opts, tab_nodes)
  end

  @doc """
  Renders a modal overlay and centered dialog card when `open?` is `true`, or a
  hidden zero-size node when `open?` is `false`.

  Options: `:title`, `:on_close`, `:width` (default `420.0`), `:theme`, `:key`.
  """
  @spec modal(boolean(), keyword() | map() | [Node.t()], [Node.t()] | Node.t()) :: Node.t()
  def modal(open?, opts_or_children \\ [], children \\ [])

  def modal(false, opts_or_children, _children) do
    # Emit a zero-size hidden placeholder rather than nil so positional
    # reconciliation keeps sibling indices stable across open/close toggles.
    opts =
      case opts_or_children do
        list when is_list(list) -> if(node_list?(list), do: %{}, else: to_map(list))
        map when is_map(map) -> map
        _ -> %{}
      end

    UI.box(
      %{
        visible: false,
        position: :absolute,
        top: 0.0,
        left: 0.0,
        width: 0.0,
        height: 0.0
      }
      |> maybe_put(:key, Map.get(opts, :key))
    )
  end

  def modal(true, opts_or_children, children) do
    {raw_opts, kids} = split_container_args(opts_or_children, children)
    opts = to_map(raw_opts)
    theme = get_theme(opts)
    title = Map.get(opts, :title)
    on_close = Map.get(opts, :on_close)
    card_width = Map.get(opts, :width, 420.0) * 1.0

    header_nodes =
      if is_binary(title) or not is_nil(on_close) do
        title_node =
          if is_binary(title) do
            UI.text(title,
              color: Theme.color(theme, :text),
              font_size: Theme.font_size(theme, :lg),
              font_weight: :bold
            )
          else
            UI.spacer()
          end

        close_nodes =
          if not is_nil(on_close) do
            [
              button("✕",
                variant: :ghost,
                on_click: on_close,
                theme: theme,
                padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)}
              )
            ]
          else
            []
          end

        [
          UI.row(
            [align: :center, justify: :space_between, gap: Theme.space(theme, :sm)],
            [title_node | close_nodes]
          )
        ]
      else
        []
      end

    dialog_card =
      card(
        [
          theme: theme,
          width: card_width,
          max_width: {:percent, 90.0},
          gap: Theme.space(theme, :md)
        ],
        header_nodes ++ List.wrap(kids)
      )

    overlay_opts =
      opts
      |> drop_widget_opts([:title, :on_close, :width])
      |> merge_defaults(%{
        position: :absolute,
        top: 0.0,
        left: 0.0,
        right: 0.0,
        bottom: 0.0,
        z_index: 1000,
        align: :center,
        justify: :center,
        background_color: {:rgba, 0, 0, 0, 140}
      })
      |> maybe_put_event(:on_click, on_close)

    UI.box(overlay_opts, [dialog_card])
  end

  @doc """
  Wraps `child` with a positioned tooltip bubble.

  Options: `:open?` / `:visible` (default `false`), `:placement` (`:top | :bottom`,
  default `:top`), `:theme`, `:key`.
  """
  @spec tooltip(String.t(), keyword() | map(), Node.t()) :: Node.t()
  def tooltip(text_content, opts \\ [], child)

  def tooltip(text_content, opts, %Node{} = child) do
    opts = to_map(opts)
    theme = get_theme(opts)
    open? = Map.get(opts, :open?, Map.get(opts, :visible, false))
    placement = Map.get(opts, :placement, :top)

    {bubble_bg, bubble_fg} =
      case theme.mode do
        :dark -> {Theme.color(theme, :surface_alt), Theme.color(theme, :text)}
        _ -> {Theme.color(theme, :text), Theme.color(theme, :surface)}
      end

    placement_opts =
      case placement do
        :bottom -> %{bottom: -30.0}
        _ -> %{top: -30.0}
      end

    children =
      if open? do
        bubble =
          UI.box(
            Map.merge(placement_opts, %{
              position: :absolute,
              left: 0.0,
              z_index: 900,
              padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
              border_radius: Theme.radius(theme, :sm),
              background_color: bubble_bg,
              border_width: 1.0,
              border_color: Theme.color(theme, :border)
            }),
            [
              UI.text(text_content,
                color: bubble_fg,
                font_size: Theme.font_size(theme, :xs),
                align: :center
              )
            ]
          )

        [child, bubble]
      else
        [child]
      end

    container_opts =
      opts
      |> drop_widget_opts([:open?, :visible, :placement])
      |> merge_defaults(%{align: :center})

    UI.stack(container_opts, children)
  end

  @doc """
  Renders a dropdown select control.

  Options: `:open?` (default `false`), `:on_toggle`, `:on_select`, `:placeholder`
  (default `"Select..."`), `:width` (default `200.0`), `:theme`, `:key`.
  """
  @spec select([{term(), String.t()}], term(), keyword() | map()) :: Node.t()
  def select(options, selected_value, opts \\ []) when is_list(options) do
    opts = to_map(opts)
    theme = get_theme(opts)
    open? = Map.get(opts, :open?, false)
    on_toggle = Map.get(opts, :on_toggle)
    on_select = Map.get(opts, :on_select)
    placeholder = Map.get(opts, :placeholder, "Select...")
    width = Map.get(opts, :width, 200.0) * 1.0

    selected_label =
      Enum.find_value(options, placeholder, fn {val, label} ->
        if val == selected_value, do: label
      end)

    has_selection? =
      Enum.any?(options, fn {val, _label} -> val == selected_value end)

    trigger_opts =
      %{
        width: width,
        padding: {Theme.space(theme, :sm), Theme.space(theme, :md)},
        justify: :space_between,
        align: :center,
        background_color: Theme.color(theme, :surface),
        border_color:
          if(open?, do: Theme.color(theme, :focus_ring), else: Theme.color(theme, :border)),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :md)
      }
      |> maybe_put_event(:on_click, on_toggle)

    trigger =
      UI.row(trigger_opts, [
        UI.text(selected_label,
          color:
            if(has_selection?,
              do: Theme.color(theme, :text),
              else: Theme.color(theme, :text_muted)
            ),
          font_size: Theme.font_size(theme, :md)
        ),
        UI.text(if(open?, do: "▲", else: "▼"),
          color: Theme.color(theme, :text_muted),
          font_size: Theme.font_size(theme, :xs)
        )
      ])

    children =
      if open? do
        option_nodes =
          Enum.map(options, fn {val, label} ->
            selected? = val == selected_value

            opt_opts =
              %{
                key: {:option, val},
                padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
                border_radius: Theme.radius(theme, :sm),
                background_color:
                  if(selected?, do: Theme.color(theme, :primary), else: @transparent)
              }
              |> maybe_put_event(:on_click, resolve_item_callback(on_select, val))

            UI.row(opt_opts, [
              UI.text(label,
                color:
                  if(selected?,
                    do: Theme.color(theme, :primary_text),
                    else: Theme.color(theme, :text)
                  ),
                font_size: Theme.font_size(theme, :md)
              )
            ])
          end)

        dropdown =
          UI.column(
            [
              position: :absolute,
              top: 38.0,
              left: 0.0,
              width: width,
              z_index: 500,
              padding: Theme.space(theme, :xs),
              gap: 2.0,
              background_color: Theme.color(theme, :surface),
              border_color: Theme.color(theme, :border),
              border_width: 1.0,
              border_radius: Theme.radius(theme, :md)
            ],
            option_nodes
          )

        [trigger, dropdown]
      else
        [trigger]
      end

    container_opts =
      opts
      |> drop_widget_opts([:open?, :on_toggle, :on_select, :placeholder])
      |> merge_defaults(%{width: width, direction: :column})

    UI.stack(container_opts, children)
  end

  @doc """
  Renders a themed multi-line text area backed by `Vitro.UI.text_area/1`.

  Options:
  - `:rows` - visible row hint used to calculate default height (default `4`)
  - `:value` - initial/controlled text content
  - `:placeholder` - placeholder string shown when empty
  - `:on_change` - event tag dispatched on text edits
  - `:disabled` - boolean (default `false`)
  - `:theme` - `%Vitro.Theme{}` (default `Vitro.Theme.light/0`)
  - `:key` - optional reconciliation key
  """
  @spec text_area(keyword() | map()) :: Node.t()
  def text_area(opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    rows = max(1, Map.get(opts, :rows, 4))
    font_size = Map.get(opts, :font_size, Theme.font_size(theme, :md))
    padding = Map.get(opts, :padding, Theme.space(theme, :sm))
    disabled? = Map.get(opts, :disabled, false)
    default_height = max(72.0, rows * (font_size * 1.45) + Theme.space(theme, :sm) * 2.0)

    defaults = %{
      multiline: true,
      height: default_height,
      padding: padding,
      font_size: font_size,
      color: Theme.color(theme, :text),
      placeholder_color: Theme.color(theme, :text_muted),
      background_color: Theme.color(theme, :surface),
      border_color: Theme.color(theme, :border),
      border_width: 1.0,
      border_radius: Theme.radius(theme, :md),
      focus_ring_color: Theme.color(theme, :focus_ring),
      opacity: if(disabled?, do: 0.6, else: 1.0)
    }

    node_opts =
      opts
      |> drop_widget_opts([])
      |> merge_defaults(defaults)
      |> Map.put(:multiline, true)

    UI.text_area(node_opts)
  end

  # --- Private Helpers ---

  defp get_theme(opts) do
    case Map.get(opts, :theme) do
      %Theme{} = theme -> theme
      _ -> Theme.light()
    end
  end

  defp button_colors(theme, :primary) do
    primary = Theme.color(theme, :primary)
    {primary, contrast_fg(primary, theme), primary, 0.0}
  end

  defp button_colors(theme, :secondary) do
    {Theme.color(theme, :surface_alt), Theme.color(theme, :text), Theme.color(theme, :border),
     1.0}
  end

  defp button_colors(theme, :danger) do
    danger = Theme.color(theme, :danger)
    {danger, contrast_fg(danger, theme), danger, 0.0}
  end

  defp button_colors(theme, :ghost) do
    {@transparent, Theme.color(theme, :primary), @transparent, 0.0}
  end

  defp button_colors(theme, _other), do: button_colors(theme, :primary)

  defp badge_colors(theme, :primary) do
    primary = Theme.color(theme, :primary)
    {primary, contrast_fg(primary, theme)}
  end

  defp badge_colors(theme, :secondary),
    do: {Theme.color(theme, :surface_alt), Theme.color(theme, :text)}

  defp badge_colors(theme, :danger) do
    danger = Theme.color(theme, :danger)
    {danger, contrast_fg(danger, theme)}
  end

  defp badge_colors(theme, :success) do
    success = Theme.color(theme, :success)
    {success, contrast_fg(success, theme)}
  end

  defp badge_colors(theme, :warning) do
    warning = Theme.color(theme, :warning)
    {warning, contrast_fg(warning, theme)}
  end

  defp badge_colors(theme, _other), do: badge_colors(theme, :primary)

  defp contrast_fg(bg, theme) do
    primary_text = Theme.color(theme, :primary_text)

    if Accessibility.wcag_aa?(primary_text, bg) do
      primary_text
    else
      dark = {:rgba, 11, 17, 32, 255}
      light = {:rgba, 255, 255, 255, 255}

      if Accessibility.contrast_ratio(dark, bg) >= Accessibility.contrast_ratio(light, bg) do
        dark
      else
        light
      end
    end
  end

  defp resolve_item_callback(nil, _item_id), do: nil
  defp resolve_item_callback(fun, item_id) when is_function(fun, 1), do: fun.(item_id)
  defp resolve_item_callback(tag, item_id), do: {tag, item_id}

  defp to_map(opts) when is_map(opts), do: opts
  defp to_map(opts) when is_list(opts), do: Map.new(opts)

  defp drop_widget_opts(opts, extra_keys) do
    # Strip widget-only options before forwarding remaining layout/style props to Vitro.Node.
    Map.drop(opts, [:theme | extra_keys])
  end

  defp merge_defaults(opts, defaults) do
    # Caller-supplied layout/style overrides take precedence over widget defaults.
    Map.merge(defaults, opts)
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val), do: Map.put(map, key, val)

  defp maybe_put_event(map, _key, nil), do: map
  defp maybe_put_event(map, key, val), do: Map.put(map, key, val)

  defp split_container_args(%Node{} = child, []), do: {[], [child]}

  defp split_container_args(children, []) when is_list(children) do
    if node_list?(children) do
      {[], children}
    else
      {children, []}
    end
  end

  defp split_container_args(opts, children), do: {opts, children}

  defp node_list?([%Node{} | _]), do: true
  defp node_list?([nil | rest]), do: node_list?(rest)
  defp node_list?(_), do: false

  defp clamp(val, min_val, _max_val) when val < min_val, do: min_val
  defp clamp(val, _min_val, max_val) when val > max_val, do: max_val
  defp clamp(val, _min_val, _max_val), do: val
end
