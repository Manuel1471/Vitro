# Getting Started with Vitro

This guide walks you through building and running your first native Vitro application in pure Elixir.

---

## 1. Prerequisites

- **Elixir** `~> 1.18` and **Erlang/OTP** (tested on Elixir 1.18.4 / OTP 28)
- **macOS native build tools:** Xcode Command Line Tools (`clang` and `Cocoa` / `CoreText` / `CoreGraphics` frameworks) to build the macOS NIF and AppKit host
- **Zero Hex dependencies:** Vitro has zero external compile or runtime dependencies (`deps: []`), so everything compiles and tests offline out of the box.

---

## 2. Compile Native Artifacts (macOS)

Compile the C protocol validator / CoreText NIF (`priv/vitro_macos_nif.so`) and the AppKit host binary (`priv/vitro_macos_host`):

```bash
mix compile
mix vitro.compile_native
```

Verify the pure-Elixir + NIF test suite passes:

```bash
mix test
```

---

## 3. Run the Showcase App

Vitro ships a unified, responsive showcase application in `examples/vitro_showcase.exs` (`VitroShowcaseApp`) that adapts automatically between Desktop (`>= 600px` wide) and Mobile (`< 600px` wide) viewports:

### Desktop (macOS with Hot Reload)

```bash
mix vitro.run examples/vitro_showcase.exs --hot-reload --width 1120 --height 720
```

`mix vitro.run` accepts:
- `--hot-reload` — Watches `.ex` / `.exs` files via `Vitro.HotReload` and re-renders on save while preserving application state.
- `--width <px>` — Initial window width (default `800`).
- `--height <px>` — Initial window height (default `600`).

### iPhone Simulator (iOS)

```bash
mix vitro.ios examples/vitro_showcase.exs
```

`mix vitro.ios` accepts:
- `--device <name_or_uuid>` — Target Simulator device (defaults to an already-booted simulator or `"iPhone 17 Pro"`).
- `--port <port>` — Localhost TCP port for the iOS Simulator bridge (default `47891`).

### What `VitroShowcaseApp` Demonstrates

- **Responsive Desktop & Mobile Chrome:** `1120x720` Desktop sidebar (`vibrancy: "sidebar"`, GPU gradient badge via `Vitro.Canvas.gradient/2`, SF Symbols, live `Vitro.DevTools.Overlay` toggle) and `402x874` Mobile safe-area layout with a floating bottom tab bar.
- **Tab 1 — Live Canvas & BEAM Telemetry:** 1-second rolling history rendered with `Vitro.Canvas` 2D binary opcodes (`clear`, `fill_rounded_rect`, `stroke_line`, `fill_circle`), `tabular_nums` metric cards, and an animated GC action (`animate_ms`).
- **Tab 2 — 100k Virtualized DataTable:** `Vitro.Widgets.Advanced.data_table/3` backed by a `{100_000, fetch_fn}` O(1) virtualized data source with sortable columns, search filtering (`focus_ring_color`), and row selection.
- **Tab 3 — Form, DatePicker, ColorPicker & RichText:** `Vitro.Form` rule-based validation, `Tab`/`Shift+Tab` keyboard focus cycling, interactive `%Date{}` calendar picker, live accent color/gradient picker, and `RichText`.
- **Tab 4 — OTP Fault-Tolerance & Persistence Lab:** Supervised `Vitro.Component` crash recovery (`ComponentServer` auto-restart without closing the app) and `Vitro.Store` DETS persistence.

---

## 4. Build Your First App

Create a module using `Vitro.App`, import `Vitro.UI`, and compose styled layouts with `Vitro.Theme` and `Vitro.Widgets`:

```elixir
defmodule HelloVitro do
  use Vitro.App

  import Vitro.UI

  alias Vitro.Theme
  alias Vitro.Widgets

  @impl true
  def init(_opts) do
    %{count: 0, dark: false}
  end

  @impl true
  def render(state) do
    theme = if state.dark, do: Theme.dark(), else: Theme.light()

    window(
      [
        key: :main_window,
        title: "Hello Vitro",
        width: 480,
        height: 320,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :md),
        direction: :column,
        align: :center,
        justify: :center,
        background_color: Theme.color(theme, :background)
      ],
      [
        text("Welcome to Vitro",
          key: :heading,
          font_size: Theme.font_size(theme, :title),
          font_weight: :bold,
          color: Theme.color(theme, :text)
        ),
        text("Clicks: #{state.count}",
          key: :counter_text,
          font_size: Theme.font_size(theme, :lg),
          color: Theme.color(theme, :text_muted)
        ),
        row([key: :actions, gap: Theme.space(theme, :md), align: :center], [
          Widgets.button("Increment",
            key: :inc_btn,
            variant: :primary,
            on_click: :increment,
            theme: theme
          ),
          Widgets.switch(state.dark,
            key: :dark_switch,
            label: "Dark Mode",
            on_change: :toggle_theme,
            theme: theme
          )
        ])
      ]
    )
  end

  @impl true
  def handle_event(:increment, _event, state) do
    %{state | count: state.count + 1}
  end

  def handle_event(:toggle_theme, _event, state) do
    %{state | dark: not state.dark}
  end

  def handle_event(_tag, _event, state), do: state
end
```

### How It Works

1. **`init/1`** returns your initial Elixir state map.
2. **`render/1`** is a pure function returning a `%Vitro.Node{}` tree.
   - `Vitro.UI` provides `window/2`, `column/2`, `row/2`, `stack/2`, `box/2`, `text/2`, `text_input/1`, `image/2`, `scroll_view/2`, `canvas/1`, `component/3`, and `spacer/1`.
   - `Vitro.Theme` provides `:light` and `:dark` color palettes (`{:rgba, r, g, b, a}`), spacing (`:none`..`:xxl`), typography sizes (`:xs`..`:title`), and radii (`:none`..`:full`).
   - `Vitro.Widgets` and `Vitro.Widgets.Advanced` compose buttons, toggles, sliders, tabs, modals, `data_table/3`, `rich_text/2`, `date_picker/2`, and `color_picker/2` purely out of `Vitro.UI` primitives.
   - **Visual & Platform Capabilities:** Use `Vitro.Canvas` for zero-copy 2D drawing and `gradient/2` strings (`background_gradient`), `Vitro.Form` for immutable form validation, `Vitro.Tray` for system tray / menu bar items, `Vitro.WindowManager` for multi-window OTP supervision, and visual props (`vibrancy`, `symbol`, `symbol_color`, `tabular_nums`, `letter_spacing`, `text_overflow`, `focus_ring_color`, `animate_ms`).
   - **Runtime Optimizations & Focus Navigation:** `Vitro.Runtime` handles `Tab`/`Shift+Tab` focus cycling across enabled `:text_input` nodes, `Vitro.Runtime.ComponentServer` memoizes unchanged component renders, `Vitro.Layout` pre-warms `Vitro.TextMetrics` in a single batch per frame, and `Vitro.Packager.desktop_vm_args/0` provides ultra-compact ERTS VM tuning for desktop releases.
3. **`handle_event/3`** receives the event tag you attached (`:increment`, `:toggle_theme`, etc.) along with the `%Vitro.Protocol.Event{}` struct and returns updated state.
4. **`handle_info/2`** (optional, default provided by `use Vitro.App`) handles arbitrary BEAM messages (timers, `Vitro.Async` completions, `Vitro.PubSub` broadcasts).

---

## 5. Testing Headlessly & Running Benchmarks

Because all UI logic runs in Elixir over `Vitro.Driver.Memory`, you can test your app without opening a native window:

```elixir
{:ok, driver} = Vitro.Driver.Memory.start_link()
{:ok, runtime} = Vitro.Runtime.start_link(app: HelloVitro, driver: driver, viewport: {480, 320})

# Inspect rendered tree or simulate click events via Vitro.Driver.Memory.simulate_event/2
```

Run the built-in performance and memory benchmarks:

```bash
mix run bench/phase0_bench.exs
mix run bench/phase1_bench.exs
mix run bench/ram_and_stress_bench.exs
mix run bench/release_rss_bench.exs
```
