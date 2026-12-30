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

## 3. Run the Included Showcase Apps

Vitro includes three runnable `.exs` showcase applications under `examples/`:

### Counter App (`examples/counter_app.exs`)

Demonstrates `Vitro.App`, `Vitro.Node`, CoreText typography, Flexbox layout, button clicks, and live text input:

```bash
mix vitro.run examples/counter_app.exs --hot-reload
```

### Notes App (`examples/notes_app.exs`)

Demonstrates `Vitro.UI`, `Vitro.Theme` (`:light` / `:dark` toggle), `Vitro.Widgets` (`tabs`, `switch`, `button`, `badge`, `card`, `divider`), `Vitro.VirtualList` over 1,000 notes, and `Vitro.Router`:

```bash
mix vitro.run examples/notes_app.exs --hot-reload
```

### BEAM Live Monitor (`examples/beam_monitor_app.exs`)

Demonstrates live Erlang/OTP introspection (`:erlang.memory/0`, `Process.list/0`), `Vitro.VirtualList`, `Widgets.progress/2`, `Widgets.tabs/3`, and periodic `Process.send_after/3` ticks:

```bash
mix vitro.run examples/beam_monitor_app.exs --hot-reload
```

`mix vitro.run` accepts:
- `--hot-reload` — Watches `.ex` / `.exs` files via `Vitro.HotReload` and re-renders on save while preserving application state.
- `--width <px>` — Initial window width (default `800`).
- `--height <px>` — Initial window height (default `600`).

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
   - `Vitro.Widgets` composes `button`, `checkbox`, `switch`, `radio`, `slider`, `progress`, `badge`, `card`, `divider`, `tabs`, `modal`, `tooltip`, and `select` purely out of `Vitro.UI` primitives.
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

Run the built-in performance benchmarks:

```bash
mix run bench/phase0_bench.exs
mix run bench/phase1_bench.exs
```
