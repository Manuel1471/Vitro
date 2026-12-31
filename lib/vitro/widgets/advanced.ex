defmodule Vitro.Widgets.Advanced do
  @moduledoc """
  Advanced theme-aware pure-Elixir widgets composed strictly over `Vitro.UI`,
  `Vitro.Widgets`, `Vitro.VirtualList`, and Vitro's 7 base primitives.

  Includes:
  - `data_table/3` and `sort_rows/3` with virtualized 10,000+ row support
  - `rich_text/2` inline styled spans, code badges, and clickable links
  - `date_picker/2` and `calendar_grid/2` backed by native Elixir `%Date{}`
  - `color_picker/2` and `rgba_to_hex/1` with presets and R/G/B/A channel bars
  """

  alias Vitro.Node
  alias Vitro.Theme
  alias Vitro.UI
  alias Vitro.VirtualList
  alias Vitro.Widgets

  @transparent {:rgba, 0, 0, 0, 0}

  @default_color_presets [
    {:rgba, 239, 68, 68, 255},
    {:rgba, 249, 115, 22, 255},
    {:rgba, 234, 179, 8, 255},
    {:rgba, 34, 197, 94, 255},
    {:rgba, 56, 189, 248, 255},
    {:rgba, 59, 130, 246, 255},
    {:rgba, 168, 85, 247, 255},
    {:rgba, 15, 23, 42, 255}
  ]

  @month_names %{
    1 => "January",
    2 => "February",
    3 => "March",
    4 => "April",
    5 => "May",
    6 => "June",
    7 => "July",
    8 => "August",
    9 => "September",
    10 => "October",
    11 => "November",
    12 => "December"
  }

  @weekdays ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]

  # ---------------------------------------------------------------------------
  # Data Table
  # ---------------------------------------------------------------------------

  @doc """
  Pure helper that sorts a list of row maps by `sort_by` in `:asc` or `:desc`
  order using stable merge sort.

  Returns `rows` unchanged when `sort_by` is `nil`.
  """
  @spec sort_rows([map()], atom() | nil, :asc | :desc) :: [map()]
  def sort_rows(rows, sort_by, sort_dir \\ :asc)

  def sort_rows(rows, nil, _sort_dir) when is_list(rows), do: rows

  def sort_rows(rows, sort_by, sort_dir)
      when is_list(rows) and sort_dir in [:asc, :desc] do
    Enum.sort(rows, fn a, b ->
      va = get_row_field(a, sort_by)
      vb = get_row_field(b, sort_by)
      cmp = compare_values(va, vb)

      case sort_dir do
        :asc -> cmp != :gt
        :desc -> cmp != :lt
      end
    end)
  end

  @doc """
  Renders a sortable, virtualized data table backed by `Vitro.VirtualList`.

  `columns` is a list of `%{key: atom(), label: String.t(), width: number()}` maps.
  `rows` may be a list of maps, a tuple of maps, or `{total_count, fetch_fn}` for
  O(1)/O(window) rendering over 10,000+ rows.

  Options:
  - `:sort_by` - active sort column key
  - `:sort_dir` - `:asc | :desc` (default `:asc`)
  - `:on_sort` - event tag (emits `{on_sort, col_key}`) or 1-arity function
  - `:selected_row` - selected row index or row map
  - `:on_select` - event tag (emits `{on_select, row_index}`) or 1/2-arity function
  - `:row_height` - fixed row height in points (default `34.0`)
  - `:viewport_height` - scrollable body viewport height (default `300.0`)
  - `:scroll_y` - vertical scroll offset (default `0.0`)
  - `:overscan` - extra buffer rows above/below viewport (default `3`)
  - `:on_scroll` - optional scroll event tag
  - `:theme` - `%Vitro.Theme{}` (default `Vitro.Theme.light/0`)
  - `:key` - reconciliation key (default `:data_table`)
  """
  @spec data_table([map()], list() | tuple() | {non_neg_integer(), function()}, keyword() | map()) ::
          Node.t()
  def data_table(columns, rows, opts \\ []) when is_list(columns) do
    opts = to_map(opts)
    theme = get_theme(opts)
    table_key = Map.get(opts, :key, :data_table)
    sort_by = Map.get(opts, :sort_by)
    sort_dir = Map.get(opts, :sort_dir, :asc)
    on_sort = Map.get(opts, :on_sort)
    selected_row = Map.get(opts, :selected_row)
    on_select = Map.get(opts, :on_select)
    row_height = Map.get(opts, :row_height, 34.0) * 1.0
    viewport_height = Map.get(opts, :viewport_height, 300.0) * 1.0
    scroll_y = Map.get(opts, :scroll_y, 0.0) * 1.0

    norm_cols = normalize_columns(columns)
    gap = Theme.space(theme, :sm)
    pad_h = Theme.space(theme, :sm)

    default_width =
      Enum.reduce(norm_cols, pad_h * 2.0, fn col, acc -> acc + col.width end) +
        max(0, length(norm_cols) - 1) * gap

    header_cells =
      Enum.map(norm_cols, fn col ->
        indicator =
          if sort_by == col.key do
            if sort_dir == :desc, do: " ▼", else: " ▲"
          else
            ""
          end

        header_label = col.label <> indicator

        cell_opts =
          %{
            key: {table_key, :col, col.key},
            width: col.width,
            height: max(24.0, row_height),
            align: :center,
            a11y_role: :button,
            a11y_label: header_label
          }
          |> maybe_put_event(:on_click, resolve_callback(on_sort, col.key))

        UI.row(cell_opts, [
          UI.text(header_label,
            color:
              if(sort_by == col.key,
                do: Theme.color(theme, :primary),
                else: Theme.color(theme, :text)
              ),
            font_size: Theme.font_size(theme, :sm),
            font_weight: :semibold,
            max_lines: 1
          )
        ])
      end)

    header_row =
      UI.row(
        [
          key: {table_key, :header},
          height: row_height,
          padding: {0.0, pad_h},
          gap: gap,
          align: :center,
          background_color: Theme.color(theme, :surface_alt),
          border_color: Theme.color(theme, :border),
          border_width: 1.0
        ],
        header_cells
      )

    display_rows =
      if is_list(rows) and not is_nil(sort_by) do
        sort_rows(rows, sort_by, sort_dir)
      else
        rows
      end

    virtual_opts =
      [
        key: {table_key, :body},
        item_height: row_height,
        viewport_height: viewport_height,
        height: viewport_height,
        scroll_y: scroll_y,
        overscan: Map.get(opts, :overscan, 3)
      ]
      |> maybe_put_kw(:on_scroll, Map.get(opts, :on_scroll))

    body =
      VirtualList.render(display_rows, virtual_opts, fn row, idx ->
        selected? = row_selected?(selected_row, row, idx)

        row_bg =
          cond do
            selected? -> Theme.color(theme, :primary)
            rem(idx, 2) == 1 -> Theme.color(theme, :surface_alt)
            true -> Theme.color(theme, :surface)
          end

        row_fg =
          if selected?, do: Theme.color(theme, :primary_text), else: Theme.color(theme, :text)

        row_opts =
          %{
            key: {table_key, :row, idx},
            height: row_height,
            padding: {0.0, pad_h},
            gap: gap,
            align: :center,
            background_color: row_bg
          }
          |> maybe_put_event(:on_click, resolve_row_select(on_select, row, idx))

        cells =
          Enum.map(norm_cols, fn col ->
            UI.text(format_cell(get_row_field(row, col.key)),
              width: col.width,
              color: row_fg,
              font_size: Theme.font_size(theme, :sm),
              max_lines: 1
            )
          end)

        UI.row(row_opts, cells)
      end)

    container_opts =
      opts
      |> drop_widget_opts([
        :sort_by,
        :sort_dir,
        :on_sort,
        :selected_row,
        :on_select,
        :row_height,
        :viewport_height,
        :scroll_y,
        :overscan,
        :on_scroll
      ])
      |> merge_defaults(%{
        key: table_key,
        width: default_width,
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :md),
        clip: true
      })

    UI.column(container_opts, [header_row, body])
  end

  # ---------------------------------------------------------------------------
  # Rich Text
  # ---------------------------------------------------------------------------

  @doc """
  Renders inline rich text spans inside a `:row` container using styled `:text`
  and code badge nodes.

  Each element of `spans` may be a `String.t()` or a map/keyword with:
  - `:text` - text content (required)
  - `:bold` - boolean
  - `:color` - `{:rgba, r, g, b, a}`
  - `:size` - font size number
  - `:code` - boolean (renders inside an inline monospace code badge)
  - `:on_click` - event tag or handler for clickable link spans
  """
  @spec rich_text([String.t() | map() | keyword()], keyword() | map()) :: Node.t()
  def rich_text(spans, opts \\ []) when is_list(spans) do
    opts = to_map(opts)
    theme = get_theme(opts)

    children =
      spans
      |> Enum.with_index()
      |> Enum.map(fn {span, idx} -> render_span(span, idx, theme) end)

    container_opts =
      opts
      |> drop_widget_opts([])
      |> merge_defaults(%{
        align: :center,
        gap: 0.0,
        flex_shrink: 0.0
      })

    UI.row(container_opts, children)
  end

  # ---------------------------------------------------------------------------
  # Date Picker
  # ---------------------------------------------------------------------------

  @doc """
  Pure helper returning a 6×7 calendar grid of `Date.t() | nil` for `year` and
  `month` aligned to Sunday-first weeks (`Su..Sa`).
  """
  @spec calendar_grid(integer(), 1..12) :: [[Date.t() | nil]]
  def calendar_grid(year, month) when is_integer(year) and month in 1..12 do
    first_day = Date.new!(year, month, 1)
    # Date.day_of_week returns 1 (Mon)..7 (Sun); rem(dow, 7) maps Sun -> 0, Mon -> 1..Sat -> 6.
    leading = rem(Date.day_of_week(first_day), 7)
    days_count = Date.days_in_month(first_day)

    dates = for day <- 1..days_count, do: Date.new!(year, month, day)
    # Pad to a fixed 6x7 (42-cell) grid so month navigation never shifts widget height.
    trailing = max(0, 42 - leading - days_count)

    (List.duplicate(nil, leading) ++ dates ++ List.duplicate(nil, trailing))
    |> Enum.chunk_every(7)
  end

  @doc """
  Renders an interactive calendar date picker backed by native `%Date{}`.

  Options:
  - `:year` / `:month` - display month/year (defaults to `selected_date` or today)
  - `:on_prev_month` - event tag or 1-arity callback for previous month button
  - `:on_next_month` - event tag or 1-arity callback for next month button
  - `:on_select` - event tag (emits `{on_select, %Date{}}`) or 1-arity callback
  - `:cell_width` - day cell width in points (default `36.0`)
  - `:cell_height` - day cell height in points (default `28.0`)
  - `:cell_size` - fallback square size when `:cell_width` is not specified
  - `:theme` - `%Vitro.Theme{}` (default `Vitro.Theme.light/0`)
  - `:key` - reconciliation key
  """
  @spec date_picker(Date.t() | nil, keyword() | map()) :: Node.t()
  def date_picker(selected_date, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    fallback_date = selected_date || Date.utc_today()
    year = Map.get(opts, :year, fallback_date.year)
    month = Map.get(opts, :month, fallback_date.month)
    cell_width = Map.get(opts, :cell_width, Map.get(opts, :cell_size, 36.0)) * 1.0
    cell_height = Map.get(opts, :cell_height, 28.0) * 1.0
    cell_gap = 4.0
    grid_width = cell_width * 7.0 + cell_gap * 6.0

    on_prev = Map.get(opts, :on_prev_month)
    on_next = Map.get(opts, :on_next_month)
    on_select = Map.get(opts, :on_select)

    month_label = "#{Map.fetch!(@month_names, month)} #{year}"

    header =
      UI.row(
        [
          width: grid_width,
          justify: :space_between,
          align: :center,
          gap: cell_gap,
          flex_shrink: 0.0
        ],
        [
          Widgets.button("<",
            key: :prev_month,
            variant: :ghost,
            theme: theme,
            flex_shrink: 0.0,
            padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
            a11y_role: :button,
            a11y_label: "Previous Month",
            on_click: resolve_month_nav(on_prev, year, month, -1)
          ),
          UI.text(month_label,
            color: Theme.color(theme, :text),
            font_size: Theme.font_size(theme, :md),
            font_weight: :semibold,
            align: :center,
            flex_shrink: 0.0
          ),
          Widgets.button(">",
            key: :next_month,
            variant: :ghost,
            theme: theme,
            flex_shrink: 0.0,
            padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
            a11y_role: :button,
            a11y_label: "Next Month",
            on_click: resolve_month_nav(on_next, year, month, 1)
          )
        ]
      )

    weekday_row =
      UI.row(
        [gap: cell_gap, align: :center, flex_shrink: 0.0],
        Enum.map(@weekdays, fn label ->
          UI.box(
            [
              width: cell_width,
              height: cell_height,
              padding: 0.0,
              align: :center,
              justify: :center,
              flex_shrink: 0.0
            ],
            [
              UI.text(label,
                color: Theme.color(theme, :text_muted),
                font_size: 12.0,
                font_weight: :semibold,
                align: :center,
                flex_shrink: 0.0
              )
            ]
          )
        end)
      )

    week_rows =
      calendar_grid(year, month)
      |> Enum.with_index()
      |> Enum.map(fn {week, w_idx} ->
        cells =
          week
          |> Enum.with_index()
          |> Enum.map(fn
            {nil, d_idx} ->
              UI.box(
                key: {:empty, w_idx, d_idx},
                width: cell_width,
                height: cell_height,
                padding: 0.0,
                align: :center,
                justify: :center,
                flex_shrink: 0.0
              )

            {%Date{} = date, _d_idx} ->
              selected? = date == selected_date
              day_iso = Date.to_iso8601(date)

              cell_opts =
                %{
                  key: {:day, day_iso},
                  width: cell_width,
                  height: cell_height,
                  padding: 0.0,
                  align: :center,
                  justify: :center,
                  flex_shrink: 0.0,
                  border_radius: Theme.radius(theme, :sm),
                  background_color:
                    if(selected?, do: Theme.color(theme, :primary), else: @transparent),
                  a11y_role: :button,
                  a11y_label: day_iso
                }
                |> maybe_put_event(:on_click, resolve_callback(on_select, date))

              UI.box(cell_opts, [
                UI.text(Integer.to_string(date.day),
                  color:
                    if(selected?,
                      do: Theme.color(theme, :primary_text),
                      else: Theme.color(theme, :text)
                    ),
                  font_size: 12.0,
                  font_weight: if(selected?, do: :bold, else: :regular),
                  align: :center,
                  flex_shrink: 0.0
                )
              ])
          end)

        UI.row([key: {:week, w_idx}, gap: cell_gap, align: :center, flex_shrink: 0.0], cells)
      end)

    weeks_grid =
      UI.column([key: :calendar_weeks, gap: cell_gap, flex_shrink: 0.0], week_rows)

    container_opts =
      opts
      |> drop_widget_opts([
        :year,
        :month,
        :on_prev_month,
        :on_next_month,
        :on_select,
        :cell_size,
        :cell_width,
        :cell_height
      ])
      |> merge_defaults(%{
        padding: 12.0,
        gap: 6.0,
        align: :center,
        flex_shrink: 0.0,
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :lg)
      })

    UI.column(container_opts, [header, weekday_row, weeks_grid])
  end

  # ---------------------------------------------------------------------------
  # Color Picker
  # ---------------------------------------------------------------------------

  @doc """
  Formats an `{:rgba, r, g, b, a}` tuple into an uppercase `#RRGGBB` string
  (when `a == 255`) or `#RRGGBBAA` string otherwise.
  """
  @spec rgba_to_hex(Theme.rgba()) :: String.t()
  def rgba_to_hex({:rgba, r, g, b, 255}) do
    "#" <> hex_byte(r) <> hex_byte(g) <> hex_byte(b)
  end

  def rgba_to_hex({:rgba, r, g, b, a}) do
    "#" <> hex_byte(r) <> hex_byte(g) <> hex_byte(b) <> hex_byte(a)
  end

  @doc """
  Renders a color picker with a live preview swatch, hex code label, preset
  swatch grid, and R/G/B/A channel bars.

  Options:
  - `:presets` - list of `{:rgba, r, g, b, a}` tuples
  - `:on_select` - event tag (emits `{on_select, rgba}`) or 1-arity callback
  - `:bar_width` - width of R/G/B/A channel bars (default `160.0`)
  - `:theme` - `%Vitro.Theme{}` (default `Vitro.Theme.light/0`)
  - `:key` - reconciliation key
  """
  @spec color_picker(Theme.rgba(), keyword() | map()) :: Node.t()
  def color_picker({:rgba, r, g, b, a} = current_rgba, opts \\ []) do
    opts = to_map(opts)
    theme = get_theme(opts)
    presets = Map.get(opts, :presets, @default_color_presets)
    on_select = Map.get(opts, :on_select)
    bar_width = Map.get(opts, :bar_width, 160.0) * 1.0
    gap = Theme.space(theme, :sm)

    preview_row =
      UI.row(
        [align: :center, gap: Theme.space(theme, :md), flex_shrink: 0.0],
        [
          UI.box(
            key: :color_preview,
            width: 36.0,
            height: 36.0,
            flex_shrink: 0.0,
            border_radius: Theme.radius(theme, :md),
            border_width: 1.5,
            border_color: Theme.color(theme, :border),
            background_color: current_rgba
          ),
          UI.column([gap: 2.0, flex_grow: 1.0, flex_shrink: 0.0], [
            UI.text(rgba_to_hex(current_rgba),
              color: Theme.color(theme, :text),
              font_family: "monospace",
              font_size: Theme.font_size(theme, :md),
              font_weight: :bold,
              flex_shrink: 0.0
            ),
            UI.text("rgba(#{r}, #{g}, #{b}, #{a})",
              color: Theme.color(theme, :text_muted),
              font_size: Theme.font_size(theme, :xs),
              min_width: 190.0,
              flex_shrink: 0.0,
              max_lines: 1
            )
          ])
        ]
      )

    swatch_nodes =
      presets
      |> Enum.with_index()
      |> Enum.map(fn {rgba, idx} ->
        active? = rgba == current_rgba

        swatch_opts =
          %{
            key: {:swatch, idx},
            width: 22.0,
            height: 22.0,
            flex_shrink: 0.0,
            border_radius: Theme.radius(theme, :sm),
            border_width: if(active?, do: 2.0, else: 1.0),
            border_color:
              if(active?, do: Theme.color(theme, :focus_ring), else: Theme.color(theme, :border)),
            background_color: rgba,
            a11y_role: :button,
            a11y_label: rgba_to_hex(rgba)
          }
          |> maybe_put_event(:on_click, resolve_callback(on_select, rgba))

        UI.box(swatch_opts)
      end)

    swatches_row =
      UI.row([key: :swatches, gap: Theme.space(theme, :xs), flex_shrink: 0.0], swatch_nodes)

    channels = [
      {"R", r, :danger},
      {"G", g, :success},
      {"B", b, :primary},
      {"A", a, :warning}
    ]

    channel_rows =
      Enum.map(channels, fn {label, value, variant} ->
        UI.row(
          [
            key: {:channel, label},
            align: :center,
            gap: Theme.space(theme, :sm),
            flex_shrink: 0.0
          ],
          [
            UI.text(label,
              width: 14.0,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text_muted),
              font_family: "monospace",
              font_size: Theme.font_size(theme, :xs),
              font_weight: :semibold
            ),
            Widgets.progress(value,
              max: 255.0,
              width: bar_width,
              height: 8.0,
              variant: variant,
              theme: theme
            ),
            UI.text(Integer.to_string(value),
              width: 36.0,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text),
              font_family: "monospace",
              font_size: Theme.font_size(theme, :xs),
              tabular_nums: true,
              align: :end
            )
          ]
        )
      end)

    container_opts =
      opts
      |> drop_widget_opts([:presets, :on_select, :bar_width])
      |> merge_defaults(%{
        padding: Theme.space(theme, :md),
        gap: gap,
        flex_shrink: 0.0,
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: Theme.radius(theme, :lg)
      })

    UI.column(container_opts, [preview_row, swatches_row | channel_rows])
  end

  # ---------------------------------------------------------------------------
  # Private Helpers
  # ---------------------------------------------------------------------------

  defp render_span(text, idx, theme) when is_binary(text) do
    UI.text(text,
      key: {:span, idx},
      color: Theme.color(theme, :text),
      font_size: Theme.font_size(theme, :md),
      flex_shrink: 0.0
    )
  end

  defp render_span(span, idx, theme) when is_list(span) do
    render_span(Map.new(span), idx, theme)
  end

  defp render_span(span, idx, theme) when is_map(span) do
    content = span |> Map.get(:text, "") |> to_string()
    bold? = Map.get(span, :bold, false)
    code? = Map.get(span, :code, false)
    on_click = Map.get(span, :on_click)
    font_size = Map.get(span, :size, Theme.font_size(theme, :md)) * 1.0

    default_color =
      if is_nil(on_click), do: Theme.color(theme, :text), else: Theme.color(theme, :primary)

    color = Map.get(span, :color, default_color)
    weight = if bold?, do: :bold, else: :regular

    if code? do
      badge_opts =
        %{
          key: {:span_code, idx},
          padding: {2.0, Theme.space(theme, :sm)},
          flex_shrink: 0.0,
          background_color: Theme.color(theme, :surface_alt),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :sm),
          align: :center,
          justify: :center
        }
        |> maybe_put_event(:on_click, on_click)

      UI.box(badge_opts, [
        UI.text(content,
          color: color,
          font_family: "monospace",
          font_size: font_size,
          font_weight: weight,
          flex_shrink: 0.0
        )
      ])
    else
      if on_click != nil do
        UI.box(
          %{
            key: {:span_link, idx},
            padding: {3.0, 4.0},
            min_height: 24.0,
            flex_shrink: 0.0,
            align: :center,
            justify: :center,
            a11y_role: :button,
            a11y_label: content,
            on_click: on_click
          },
          [
            UI.text(content,
              key: {:span, idx},
              color: color,
              font_size: font_size,
              font_weight: weight
            )
          ]
        )
      else
        UI.text(content,
          key: {:span, idx},
          color: color,
          font_size: font_size,
          font_weight: weight,
          flex_shrink: 0.0
        )
      end
    end
  end

  defp normalize_columns(columns) do
    Enum.map(columns, fn col ->
      col_map = if is_list(col), do: Map.new(col), else: col
      key = Map.fetch!(col_map, :key)
      label = Map.get(col_map, :label, to_string(key))
      width = Map.get(col_map, :width, 120.0) * 1.0
      %{key: key, label: label, width: width}
    end)
  end

  defp get_row_field(row, key) when is_map(row), do: Map.get(row, key)
  defp get_row_field(row, key) when is_list(row), do: Keyword.get(row, key)
  defp get_row_field(_row, _key), do: nil

  defp format_cell(nil), do: ""
  defp format_cell(val) when is_binary(val), do: val
  defp format_cell(val), do: to_string(val)

  # Use calendar comparison for Date/DateTime structs because Erlang's `<`
  # compares structs by internal map-key order rather than chronological order.
  defp compare_values(nil, nil), do: :eq
  defp compare_values(nil, _), do: :gt
  defp compare_values(_, nil), do: :lt
  defp compare_values(%Date{} = a, %Date{} = b), do: Date.compare(a, b)
  defp compare_values(%DateTime{} = a, %DateTime{} = b), do: DateTime.compare(a, b)
  defp compare_values(%NaiveDateTime{} = a, %NaiveDateTime{} = b), do: NaiveDateTime.compare(a, b)
  defp compare_values(a, b) when a == b, do: :eq
  defp compare_values(a, b) when a < b, do: :lt
  defp compare_values(_, _), do: :gt

  defp row_selected?(nil, _row, _idx), do: false
  defp row_selected?(idx, _row, idx) when is_integer(idx), do: true
  defp row_selected?(selected, row, _idx) when is_map(selected), do: selected == row
  defp row_selected?(_selected, _row, _idx), do: false

  defp resolve_callback(nil, _arg), do: nil
  defp resolve_callback(fun, arg) when is_function(fun, 1), do: fun.(arg)
  defp resolve_callback(tag, arg), do: {tag, arg}

  defp resolve_row_select(nil, _row, _idx), do: nil
  defp resolve_row_select(fun, row, idx) when is_function(fun, 2), do: fun.(row, idx)
  defp resolve_row_select(fun, _row, idx) when is_function(fun, 1), do: fun.(idx)
  defp resolve_row_select(tag, _row, idx), do: {tag, idx}

  defp resolve_month_nav(nil, _year, _month, _delta), do: nil

  defp resolve_month_nav(fun, year, month, delta) when is_function(fun, 1) do
    {next_y, next_m} = shift_month(year, month, delta)
    fun.({next_y, next_m})
  end

  defp resolve_month_nav(tag, _year, _month, _delta), do: tag

  defp shift_month(year, 1, -1), do: {year - 1, 12}
  defp shift_month(year, month, -1), do: {year, month - 1}
  defp shift_month(year, 12, 1), do: {year + 1, 1}
  defp shift_month(year, month, 1), do: {year, month + 1}

  defp hex_byte(n) when is_number(n) do
    n
    |> round()
    |> max(0)
    |> min(255)
    |> Integer.to_string(16)
    |> String.pad_leading(2, "0")
  end

  defp get_theme(opts) do
    case Map.get(opts, :theme) do
      %Theme{} = theme -> theme
      _ -> Theme.light()
    end
  end

  defp to_map(opts) when is_map(opts), do: opts
  defp to_map(opts) when is_list(opts), do: Map.new(opts)

  defp drop_widget_opts(opts, extra_keys) do
    Map.drop(opts, [:theme | extra_keys])
  end

  defp merge_defaults(opts, defaults), do: Map.merge(defaults, opts)

  defp maybe_put_event(map, _key, nil), do: map
  defp maybe_put_event(map, key, val), do: Map.put(map, key, val)

  defp maybe_put_kw(kw, _key, nil), do: kw
  defp maybe_put_kw(kw, key, val), do: Keyword.put(kw, key, val)
end
