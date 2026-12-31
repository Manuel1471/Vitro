# UI DSL, Layout, Themes, and Widgets

Vitro's UI layer is pure Elixir. You construct declarative `%Vitro.Node{}` trees with `Vitro.UI`, lay them out with `Vitro.Layout` (a pure-Elixir incremental Flexbox engine), style them with `Vitro.Theme` tokens and native visual polish props, and compose rich interfaces using `Vitro.Widgets`, `Vitro.Widgets.Advanced`, `Vitro.VirtualList`, `Vitro.Form`, `Vitro.Canvas`, `Vitro.Animation`, and `Vitro.Router`.

> **See also:** [Primitives Specification](../spec/primitives.md) · [Stateful Components & OTP](components_and_otp.md) · [Desktop, Tray, Auth & Accessibility](desktop_and_auth.md)

---

## 1. `Vitro.UI` DSL Overview

`import Vitro.UI` gives you zero-macro, pipe-friendly functions that build `%Vitro.Node{}` structs over Vitro's 7 native primitives (`:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas`) plus `:component` placeholders.

Every container builder accepts `(opts, children)`, `(children)`, or `(opts)` (and `window/2` also accepts `(title, opts_or_children)`). Options can be passed as a keyword list or a map, and `nil` children are filtered out automatically.

| Function | Underlying Primitive | Purpose & Notes |
| --- | --- | --- |
| `window(opts_or_title_or_children \\ [], children_or_opts \\ [])` | `:window` | Root OS window node. Supports `title`, `app_name`, `app_icon`, `resizable`, `on_close`, `on_resize`. |
| `column(opts_or_children \\ [], children \\ [])` | `:view` | Vertical Flexbox container (`direction: :column`). |
| `row(opts_or_children \\ [], children \\ [])` | `:view` | Horizontal Flexbox container (`direction: :row`). |
| `stack(opts_or_children \\ [], children \\ [])` | `:view` | General `:view` container intended for overlapping `position: :absolute` children. |
| `box(opts_or_children \\ [], children \\ [])` | `:view` | General-purpose `:view` container (defaults to `direction: :column`). |
| `text(content, opts \\ [])` | `:text` | Leaf text node. Non-binary `content` values are converted via `to_string/1`. |
| `text_input(opts \\ [])` | `:text_input` | Editable single-line, multiline, or secure input field (`Vitro.Node.text_input/2` also accepts `(value, opts)`). |
| `image(source_or_opts, opts \\ [])` | `:image` | Leaf image node accepting a file path/`file://` URI (`:source`) or an SF Symbol (`:symbol`). |
| `scroll_view(opts_or_children \\ [], children \\ [])` | `:scroll_view` | Scrollable clipped viewport with `:content_width`, `:content_height`, `:scroll_x`, `:scroll_y`, `:on_scroll`. |
| `canvas(opts \\ [])` | `:canvas` | Immediate-mode 2D drawing surface driven by `Vitro.Canvas` binary `:commands`. |
| `component(module, id, props \\ %{})` | `:component` | Mounts a supervised `Vitro.Component` process with automatic key `{:component, module, id}`. |
| `spacer(opts \\ [])` | `:view` | Empty `:view` with `flex_grow: 1.0` (unless overridden) for pushing siblings apart. |

### Reconciliation Hints: `:key` and `:memo`

- **`:key`** — Assign stable keys (`key: {:row, item.id}`) on dynamic lists and interactive nodes so `Vitro.Reconciler` matches and patches nodes in O(1) instead of destroying and recreating native views.
- **`:memo`** — Pass any term (e.g. `memo: {item.id, item.version}` or `memo: state.static_props`). When `:memo` compares equal across renders, `Vitro.Reconciler` skips diffing the entire subtree.

```elixir
defmodule ProfileCard do
  use Vitro.App
  import Vitro.UI

  @impl true
  def init(_opts), do: %{name: "Ada Lovelace", role: "Systems Architect"}

  @impl true
  def render(state) do
    window([title: "Profile", width: 480.0, height: 240.0, padding: 20.0], [
      row([key: :card, gap: 12.0, align: :center, padding: 16.0, border_radius: 12.0,
           background_color: {:rgba, 30, 41, 59, 255}], [
        image(key: :avatar, symbol: "person.crop.circle.fill",
              symbol_color: {:rgba, 56, 189, 248, 255}, width: 40.0, height: 40.0),
        column([key: :meta, gap: 4.0, flex_grow: 1.0], [
          text(state.name, key: :name, font_size: 18.0, font_weight: :bold,
               color: {:rgba, 248, 250, 252, 255}),
          text(state.role, key: :role, font_size: 13.0,
               color: {:rgba, 148, 163, 184, 255})
        ]),
        spacer(key: :push),
        text("Online", key: :status, font_size: 12.0, color: {:rgba, 34, 197, 94, 255})
      ])
    ])
  end
end
```

---

## 2. Live Window Branding Props

Vitro supports updating application branding both at launch (`mix vitro.run ... --name "My App" --icon "sf:bolt.fill:#38BDF8"`) and **live at runtime** via `:window` properties:

| Prop | Category | Accepted Values | Behavior |
| --- | --- | --- | --- |
| `title` | `:visual` | `String.t()` | Sets the native window title bar text. |
| `app_name` | `:visual` | `String.t()` \| `nil` | Updates the application menu title and `"Quit <name>"` menu item dynamically (macOS AppKit). Also forwarded at startup via `--name`. |
| `app_icon` | `:visual` | `"default"`, `"sf:<symbol>[:#RRGGBB]"`, or local `.png` / `.icns` path | Updates the Dock / application icon dynamically at runtime. Also forwarded at startup via `--icon`. |

### `app_icon` Formats

- **`"default"`** (or `nil` / `""`): Draws Vitro's built-in 512×512 squircle crystal `"V"` icon.
- **`"sf:<symbol>"`**: Renders a macOS SF Symbol centered on the dark squircle dock background (default accent `#38BDF8`), e.g. `"sf:bolt.fill"`.
- **`"sf:<symbol>:#RRGGBB"`** (or `#RRGGBBAA`): Tints the SF Symbol with the specified hex color and soft glow, e.g. `"sf:flame.fill:#F97316"`.
- **Local image path**: Passing a path to a `.png` or `.icns` file loads it via `NSImage`. If the path or symbol cannot be resolved, Vitro safely falls back to `"default"`.

```elixir
window(
  [
    key: :main_window,
    title: "#{state.app_name} — Workspace",
    app_name: state.app_name,
    app_icon: state.app_icon, # e.g. "sf:bolt.fill:#38BDF8" or "/path/to/icon.png"
    width: 1120.0,
    height: 720.0
  ],
  children
)
```

---

## 3. Flexbox Layout Reference

`Vitro.Layout` (configured via `Vitro.Layout.Style`) runs incrementally across frames, caching styles and intrinsic measurements and skipping clean subtrees in O(1) time.

| Prop | Type / Values | Default | Notes |
| --- | --- | --- | --- |
| `direction` | `:column \| :row` | `:column` | Main axis for `:view` containers. (`:scroll_view` uses `:vertical \| :horizontal \| :both` natively.) |
| `gap` | `number()` | `0.0` | Spacing in logical points between flow children along the main axis. |
| `padding` | `p \| {v, h} \| {t, r, b, l}` | `{0.0, 0.0, 0.0, 0.0}` | Inner insets subtracted from content box before laying out children. |
| `margin` | `m \| {v, h} \| {t, r, b, l}` | `{0.0, 0.0, 0.0, 0.0}` | Outer spacing around a child inside its parent's content box. |
| `width`, `height` | `:auto \| number() \| {:percent, pct}` | `:auto` | Explicit size, content-driven `:auto`, or `{:percent, 100.0}` relative to parent content box. |
| `min_width`, `min_height` | `number()` | `0.0` | Lower bound applied after flex distribution and percentage resolution. |
| `max_width`, `max_height` | `:infinity \| number()` | `:infinity` | Upper bound applied to intrinsic and flexed dimensions. |
| `flex_grow` | `number()` | `0.0` | Share of positive remaining main-axis space distributed proportionally across siblings. |
| `flex_shrink` | `number()` | `1.0` | Shrink factor scaled by base size when flow children overflow the container's main axis. |
| `justify` | `:start \| :center \| :end \| :space_between \| :space_around \| :space_evenly` | `:start` | Main-axis alignment/distribution of free space after flex sizing. |
| `align` | `:stretch \| :start \| :center \| :end` | `:stretch` | Cross-axis alignment on containers. (**Note:** on `:text`, `align` is `:visual` text alignment: `:left \| :center \| :right`.) |
| `position` | `:relative \| :absolute` | `:relative` | `:absolute` removes the child from flex flow and positions it against parent bounds. |
| `top`, `left`, `right`, `bottom` | `number() \| nil` | `nil` | Offsets for `position: :absolute`. Setting both `left` & `right` (with `width: :auto`) stretches width; same for `top` & `bottom`. |

### Percentages and Absolute Overlay Patterns

- **Percentages**: `{:percent, 50.0}` resolves against the parent's content box (or the parent's full box for `position: :absolute` children). If the parent's reference axis is `:infinity` during unconstrained intrinsic measurement, `{:percent, _}` falls back to `:auto`.
- **Absolute overlays**: Use `stack/2` (or `box/2`) with `position: :absolute` children. Combining `top: 0.0, left: 0.0, right: 0.0, bottom: 0.0` fills the parent completely (used by `Vitro.Widgets.modal/3`).

---

## 4. Visual & Native Polish Props

Every visual property in `Vitro.Node` is diffed by `Vitro.Reconciler` and sent in compact `UPDATE_PROPS` batches.

| Prop | Primitives | Type / Accepted Values | Native Behavior |
| --- | --- | --- | --- |
| `background_color` | All 7 primitives | `{:rgba, r, g, b, a} \| nil` | Fill color. On `:window` (macOS), luminance `< 0.45` automatically switches window chrome to `DarkAqua`. |
| `background_gradient` | `:window`, `:view`, `:text_input`, `:image`, `:scroll_view`, `:canvas` | `"linear:<angle>:#RRGGBBAA,#RRGGBBAA"` | Linear gradient rendered via `CAGradientLayer` on macOS/iOS (`Vitro.Canvas.gradient/2` builds this format). |
| `vibrancy` | `:window`, `:view`, `:text_input`, `:scroll_view` | `"sidebar" \| "header" \| "hud" \| "popover" \| "under_window" \| "none"` | Native backdrop blur (`NSVisualEffectView` on macOS, CSS/backdrop styling on Linux GTK4, acrylic/dark tint on Windows). On `:window`, makes the window non-opaque. |
| `border_color`, `border_width`, `border_radius` | `:view`, `:text_input`, `:image`, `:scroll_view`, `:canvas` | `rgba \| nil`, `float()`, `float()` | Layer border stroke and rounded corners (`border_radius` also applies to `:image`). |
| `shadow_opacity`, `shadow_radius`, `shadow_offset_y` | `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas` | `0.0..1.0`, `float()` (default `6.0`), `float()` (default `2.0`) | Drop shadow on native layer. Rounded bordered cards (`cornerRadius >= 8`, `borderWidth > 0`) receive a subtle `0.10` default shadow when `shadow_opacity` is omitted. |
| `opacity` | `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas` | `0.0..1.0` (default `1.0`) | View alpha multiplier. |
| `animate_ms` | All 7 primitives | `number()` (ms, default `0.0`) | Smoothly animates `background_color` and `opacity` changes on the native layer (`CABasicAnimation` ease-in-out on macOS/iOS, CSS transitions on GTK4). |
| `tabular_nums` | `:text`, `:text_input` | `boolean()` (default `false`) | Enables proportional-width/monospaced figure glyphs so live numbers and clocks do not jitter horizontally. |
| `letter_spacing` | `:text`, `:text_input` | `number() \| nil` | Tracking adjustment in points (`NSKernAttributeName` / Pango letter-spacing). |
| `max_lines`, `text_overflow` | `:text` | `pos_integer() \| nil`, `:ellipsis \| :clip \| :wrap` | Limits wrapped line count and controls truncation (`NSLineBreakByTruncatingTail` / `NSLineBreakByClipping`). |
| `symbol`, `symbol_color` | `:image` | `String.t()`, `{:rgba, r, g, b, a}` | Renders native SF Symbols on Apple platforms and maps common SF Symbol names (e.g. `"magnifyingglass"`, `"gearshape"`, `"bolt.shield.fill"`) to XDG icons on Linux GTK4 and Segoe glyphs on Windows. |
| `focus_ring_color` | `:text_input` | `{:rgba, r, g, b, a}` | Draws a custom >= 2pt colored border highlight while the input holds focus. |

---

## 5. `Vitro.Theme` Design Tokens

`Vitro.Theme` ships high-contrast `:light` and `:dark` palettes with spacing, typography, and corner-radius scales:

```elixir
theme = Vitro.Theme.dark()

custom_theme =
  Vitro.Theme.merge(theme, %{
    colors: %{primary: {:rgba, 56, 189, 248, 255}, primary_text: {:rgba, 15, 23, 42, 255}},
    radii: %{md: 8.0}
  })

bg = Vitro.Theme.color(custom_theme, :background)
pad = Vitro.Theme.space(custom_theme, :lg)        # 16.0
size = Vitro.Theme.font_size(custom_theme, :lg)   # 16.0
rad = Vitro.Theme.radius(custom_theme, :md)       # 8.0
```

- **Constructors**: `Theme.light/0`, `Theme.dark/0`, `Theme.for_mode/1` (`:light | :dark`), `Theme.merge/2`.
- **Color tokens** (`Theme.color/2`): `:background`, `:surface`, `:surface_alt`, `:border`, `:text`, `:text_muted`, `:primary`, `:primary_text`, `:danger`, `:success`, `:warning`, `:focus_ring`.
- **Spacing tokens** (`Theme.space/2`): `:none` (`0.0`), `:xs` (`4.0`), `:sm` (`8.0`), `:md` (`12.0`), `:lg` (`16.0`), `:xl` (`24.0`), `:xxl` (`32.0`).
- **Typography tokens** (`Theme.font_size/2`): `:xs` (`11.0`), `:sm` (`12.0`), `:md` (`14.0`), `:lg` (`16.0`), `:xl` (`20.0`), `:xxl` (`24.0`), `:title` (`28.0`).
- **Radius tokens** (`Theme.radius/2`): `:none` (`0.0`), `:sm` (`4.0`), `:md` (`6.0`), `:lg` (`8.0`), `:xl` (`12.0`), `:full` (`9999.0`).

---

## 6. `Vitro.Widgets` & `Vitro.Widgets.Advanced`

All widgets accept `:theme` (default `Vitro.Theme.light/0`), `:key`, and standard layout/visual overrides, returning pure `%Vitro.Node{}` subtrees.

### Core Widgets (`Vitro.Widgets`)

| Function | Signature / Key Options |
| --- | --- |
| `button/2` | `Widgets.button(label, variant: :primary \| :secondary \| :danger \| :ghost, on_click: tag, disabled: false, theme: theme)` — automatically sets `a11y_role: :button`, `a11y_label: label`. |
| `checkbox/2` | `Widgets.checkbox(checked?, label: "Remember me", on_change: tag, disabled: false, theme: theme)` |
| `switch/2` | `Widgets.switch(on?, label: "Dark Mode", on_change: tag, disabled: false, theme: theme)` |
| `radio/2` | `Widgets.radio(selected?, label: "Option A", on_select: tag, disabled: false, theme: theme)` |
| `slider/2` | `Widgets.slider(value, min: 0.0, max: 100.0, width: 200.0, on_change: tag, disabled: false, theme: theme)` |
| `progress/2` | `Widgets.progress(value, max: 1.0, width: 200.0, height: 8.0, variant: :primary \| :success \| :warning \| :danger, theme: theme)` |
| `badge/2` | `Widgets.badge(label, variant: :primary \| :secondary \| :danger \| :success \| :warning, theme: theme)` |
| `card/2` | `Widgets.card(opts_or_children, children)` — padded surface container with border & radius. |
| `divider/1` | `Widgets.divider(orientation: :horizontal \| :vertical, thickness: 1.0, theme: theme)` |
| `tabs/3` | `Widgets.tabs([{id, label}], active_id, on_select: :select_tab, theme: theme)` — dispatches `{:select_tab, id}` or `fun.(id)`. |
| `modal/3` | `Widgets.modal(open?, [title: "Confirm", on_close: :close_modal, width: 420.0, theme: theme], children)` |
| `tooltip/3` | `Widgets.tooltip(text, [open?: true, placement: :top \| :bottom, theme: theme], child_node)` |
| `select/3` | `Widgets.select([{val, label}], selected_val, open?: open?, on_toggle: :toggle, on_select: :pick, placeholder: "Select...", width: 200.0, theme: theme)` |

### Advanced Widgets (`Vitro.Widgets.Advanced`)

#### `data_table/3` and `sort_rows/3`

Renders a sortable, virtualized data table backed by `Vitro.VirtualList`. `rows` can be a list of maps, a tuple of maps, or `{total_count, fetch_fn}` for 100k+ row datasets:

```elixir
columns = [
  %{key: :id, label: "ID", width: 70.0},
  %{key: :service, label: "Service", width: 180.0},
  %{key: :latency_ms, label: "Latency (ms)", width: 110.0}
]

Advanced.data_table(columns, {100_000, &fetch_row/1},
  key: :services_table,
  sort_by: state.sort_by,
  sort_dir: state.sort_dir,
  on_sort: :sort_column,        # emits {:sort_column, col_key}
  selected_row: state.selected,
  on_select: :select_row,        # emits {:select_row, row_index}
  row_height: 34.0,
  viewport_height: 360.0,
  scroll_y: state.scroll_y,
  on_scroll: :table_scroll,
  theme: theme
)
```

For in-memory lists, `Advanced.sort_rows(rows, sort_by, :asc | :desc)` sorts maps stably (including `%Date{}`, `%DateTime{}`, `%NaiveDateTime{}`, numbers, and strings).

#### `rich_text/2`

Renders inline styled spans, monospace code pills, and clickable links in a `:row`:

```elixir
Advanced.rich_text(
  [
    "Run ",
    %{text: "mix vitro.run", code: true},
    " or read the ",
    %{text: "Docs", bold: true, color: Theme.color(theme, :primary), on_click: :open_docs},
    "."
  ],
  key: :intro_rich_text,
  theme: theme
)
```

#### `date_picker/2` and `calendar_grid/2`

Renders a Sunday-first 6×7 calendar backed by native Elixir `%Date{}` (`calendar_grid/2` returns `[[Date.t() | nil]]`):

```elixir
Advanced.date_picker(state.selected_date,
  key: :release_date,
  year: state.year,
  month: state.month,
  on_prev_month: :prev_month,
  on_next_month: :next_month,
  on_select: :pick_date,        # emits {:pick_date, %Date{}}
  theme: theme
)
```

#### `color_picker/2` and `rgba_to_hex/1`

Renders a color swatch preview, hex readout (`rgba_to_hex/1`), preset swatches, and R/G/B/A progress bars:

```elixir
Advanced.color_picker(state.accent_color,
  key: :accent_picker,
  presets: [{:rgba, 56, 189, 248, 255}, {:rgba, 168, 85, 247, 255}],
  on_select: :pick_color,       # emits {:pick_color, {:rgba, r, g, b, a}}
  theme: theme
)
```

---

## 7. `Vitro.VirtualList` (100k+ Rows)

`Vitro.VirtualList` computes the visible window in O(1) time via `visible_range/5` and mounts only the visible rows plus `:overscan` inside a `:scroll_view` with exact `:content_height` and an absolutely positioned inner window container.

```elixir
Vitro.VirtualList.render(
  {100_000, fn idx -> %{id: idx + 1, label: "Event ##{idx + 1}"} end},
  [
    key: :audit_log,
    item_height: 36.0,
    viewport_height: 400.0,
    height: 400.0,
    scroll_y: state.scroll_y,
    overscan: 3,
    on_scroll: :log_scrolled
  ],
  fn item, idx ->
    row([key: {:log_row, idx}, height: 36.0, padding: {0.0, 12.0}, align: :center], [
      text("#{item.id}: #{item.label}", font_size: 13.0, tabular_nums: true)
    ])
  end
)
```

Supported data sources for `VirtualList.render/3`:
- `{total_count, fetch_fn}` where `fetch_fn` is `(index -> item)` or `(start_index, count -> [item])` (O(1) / O(window) memory and CPU)
- A `tuple` of items (O(1) `elem/2` access)
- A `list` of items
- A non-negative `integer` count (passes the integer index to `render_item_fn`)

---

## 8. `Vitro.Form` Validation

`Vitro.Form` provides immutable form state, dirty/touched tracking, and synchronous rule validation:

```elixir
alias Vitro.Form

form =
  Form.new(
    %{email: "", password: ""},
    %{
      email: [:required, {:format, ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/}],
      password: [:required, {:min_length, 8}, {:max_length, 64}],
      confirm: [{:custom, fn val, all -> if val == all.password, do: :ok, else: {:error, "must match password"} end}]
    }
  )

form = form |> Form.touch(:email) |> Form.set_field(:email, "dev@vitro.dev")
err = Form.field_error(form, :email)   # nil or first error string
all_errors = Form.errors(form)         # %{field => [String.t(), ...]}
valid? = Form.valid?(form)             # validates all rules; returns boolean()
values = Form.values(form)             # %{email: "dev@vitro.dev", ...}
```

Built-in rules: `:required`, `{:min_length, n}`, `{:max_length, n}`, `{:format, %Regex{}}`, and `{:custom, fn val -> ... end | fn val, all_values -> ... end}`. Calling `Form.validate/1` validates all declared fields and returns the updated `%Vitro.Form{}`.

---

## 9. `Vitro.Canvas` (2D Binary Opcodes & Gradients)

`Vitro.Canvas` builds a compact Big-Endian binary command stream (`iodata` accumulated in reverse, finalized via `to_binary/1`) interpreted directly by the native 2D GPU/CoreGraphics/Cairo/Direct2D backends:

| Function | Wire Opcode | Payload |
| --- | --- | --- |
| `Canvas.clear(cmds, rgba)` | `0x06` | `r, g, b, a` (4×`u8`) |
| `Canvas.fill_rect(cmds, x, y, w, h, rgba)` | `0x01` | `x, y, w, h` (4×`f32`) + `rgba` |
| `Canvas.fill_rounded_rect(cmds, x, y, w, h, radius, rgba)` | `0x02` | `x, y, w, h, radius` (5×`f32`) + `rgba` |
| `Canvas.stroke_rect(cmds, x, y, w, h, line_w, rgba)` | `0x03` | `x, y, w, h, line_w` (5×`f32`) + `rgba` |
| `Canvas.fill_circle(cmds, cx, cy, radius, rgba)` | `0x04` | `cx, cy, radius` (3×`f32`) + `rgba` |
| `Canvas.stroke_line(cmds, x1, y1, x2, y2, line_w, rgba)` | `0x05` | `x1, y1, x2, y2, line_w` (5×`f32`) + `rgba` |

```elixir
alias Vitro.Canvas

commands =
  Canvas.new()
  |> Canvas.clear({:rgba, 15, 23, 42, 255})
  |> Canvas.fill_rounded_rect(12.0, 12.0, 160.0, 80.0, 10.0, {:rgba, 30, 41, 59, 255})
  |> Canvas.stroke_line(20.0, 70.0, 160.0, 30.0, 2.5, {:rgba, 56, 189, 248, 255})
  |> Canvas.fill_circle(160.0, 30.0, 5.0, {:rgba, 56, 189, 248, 255})
  |> Canvas.to_binary()

canvas(key: :sparkline, width: 184.0, height: 104.0, antialias: true, commands: commands)
```

For `background_gradient`, use `Canvas.gradient(angle_deg, stops)` (requires at least 2 `{:rgba, r, g, b, a}` stops):

```elixir
grad = Canvas.gradient(135, [{:rgba, 56, 189, 248, 255}, {:rgba, 99, 102, 241, 255}])
box(width: 40.0, height: 40.0, border_radius: 10.0, background_gradient: grad)
```

---

## 10. `Vitro.Animation` (`Tween` & `Spring`)

`Vitro.Animation` provides deterministic pure-Elixir animation math for 60/120 Hz frame ticks (`Process.send_after/3`), supporting both numbers and `{:rgba, r, g, b, a}` colors:

- **Easing curves (`Animation.ease/2`)**: `:linear`, `:ease_in`, `:ease_out`, `:ease_in_out`, `:ease_in_cubic`, `:ease_out_cubic`, and `{:cubic_bezier, x1, y1, x2, y2}`.
- **Interpolation (`Animation.lerp/3`)**: interpolates floats or `{:rgba, r, g, b, a}` tuples.
- **`Vitro.Animation.Tween`**: finite-duration timeline (`tween/4`, `step/2`, `value/1`, `done?/1`).
- **`Vitro.Animation.Spring`**: sub-stepped semi-implicit Euler harmonic spring (`spring/2`, `step/2`, `settled?/1`) stable across arbitrary frame deltas.

```elixir
alias Vitro.Animation.{Spring, Tween}

# Finite-duration color or scalar tween
tw =
  Tween.tween({:rgba, 30, 41, 59, 255}, {:rgba, 56, 189, 248, 255}, 250, :ease_out_cubic)
  |> Tween.step(16.0)

current_color = Tween.value(tw)
finished? = Tween.done?(tw)

# Damped spring physics
sp =
  Spring.spring(0.0, target: 120.0, stiffness: 220.0, damping: 24.0, mass: 1.0, precision: 0.01)
  |> Spring.step(16.0)

x_offset = sp.position
settled? = Spring.settled?(sp)
```

---

## 11. `Vitro.Router` Navigation Stack

`Vitro.Router` manages an immutable, root-guarded navigation stack of `%{path: atom() | String.t(), params: map()}` routes:

```elixir
alias Vitro.Router

router = Router.new(:home, %{filter: :all})
router = Router.push(router, :project_detail, %{id: 42})
%{path: :project_detail, params: %{id: 42}} = Router.current(router)

Router.depth(router)    # 2
Router.can_pop?(router) # true

router = Router.replace(router, :project_settings, %{id: 42})
router = Router.pop(router) # back to :home; calling pop/1 at depth 1 is a safe no-op
```
