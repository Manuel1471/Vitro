# Getting Started with Vitro

This guide takes you from zero to a running native desktop/mobile Vitro application in pure Elixir, and walks through building an interactive app with headless tests.

---

## 1. Prerequisites

- **Elixir** `~> 1.18` and **Erlang/OTP** (tested on Elixir `1.18` / OTP `28`).
- **Zero Hex dependencies:** Vitro has `deps: []` in `mix.exs`, so everything compiles and tests offline without Hex packages.
- **Native toolchain (depending on target):**
  - **macOS:** Xcode Command Line Tools (`clang` with `Cocoa`, `CoreText`, `CoreGraphics`, and `UniformTypeIdentifiers` frameworks). Full Xcode + iOS Simulator runtime is required only if running `mix vitro.ios`.
  - **Linux:** `gcc`/`clang`, `make`, and development headers for GTK4, Pango, and Cairo (`libgtk-4-dev`, `libpango1.0-dev`, `libcairo2-dev`, `pkg-config`).
  - **Windows:** MSYS2 `UCRT64` (`mingw-w64-ucrt-x86_64-gcc` and `make`).

---

## 2. Create a New Application (`mix vitro.new`)

To scaffold a standalone Vitro desktop project, run:

```bash
mix vitro.new my_app
cd my_app
```

Pass `--module CustomModule` (`-m`) to override the root module name, or `--force` to overwrite existing files.

`mix vitro.new` generates a complete project structure:

- `mix.exs` — configures `{:vitro, "~> 0.1"}` and a `:vitro` metadata block (`name`, `app_module`, `bundle_id`).
- `.formatter.exs` — standard Elixir formatter configuration.
- `lib/my_app.ex` — top-level module exposing `app_module/0`.
- `lib/my_app/app.ex` — a dark-mode `Vitro.App` counter built with `Vitro.UI`, `Vitro.Theme`, and `Vitro.Widgets`.
- `test/test_helper.exs` & `test/my_app_test.exs` — headless `ExUnit` test using `Vitro.Driver.Memory` and `Vitro.Runtime`.
- `README.md` — quick commands for running and packaging.

> **Working from a local Vitro checkout?** In `my_app/mix.exs`, swap `{:vitro, "~> 0.1"}` for `{:vitro, path: "../Vitro"}` (adjusting the relative path to your checkout).

Fetch dependencies and run the generated headless test suite immediately:

```bash
mix deps.get
mix test
mix vitro.run MyApp.App --hot-reload
```

---

## 3. Native Binaries: `mix vitro.setup` vs `mix vitro.compile_native`

Vitro renders through thin OS host binaries and NIFs stored in `priv/`:

- **`mix vitro.setup`** — Checks `priv/` for your host triple's native artifacts (`Vitro.Precompiled`) and, if missing (or with `--force`), downloads the precompiled release tarball over HTTPS (`:httpc`) and extracts it into `priv/`.
  - Use `--check` to inspect local `priv/` binaries without downloading or compiling.
  - Use `--build-fallback` to automatically fall back to `mix vitro.compile_native` when a precompiled release archive is unavailable (e.g., offline or unreleased local dev).
- **`mix vitro.compile_native`** — Runs `make -C c_src all` locally on macOS to compile:
  - `priv/vitro_macos_nif.so` (CoreText text measurement & binary protocol validator NIF)
  - `priv/vitro_macos_host` (AppKit windowing & GPU rendering host)
  - `priv/vitro_macos_dialogs` (native Cocoa `NSOpenPanel` / `NSSavePanel` / `NSAlert` helper)

In this repository, compile and verify the suite with:

```bash
mix compile
mix vitro.setup --check
mix vitro.compile_native
mix test
```

On Linux or Windows (or headless CI without macOS frameworks), exclude `:macos`-tagged tests:

```bash
mix test --exclude macos
```

---

## 4. Running with Hot Reload, App Name & Dock Icon

Vitro ships a responsive showcase app (`examples/vitro_showcase.exs`, `VitroShowcaseApp`) that adapts automatically between Desktop (`>= 600px` wide) and Mobile (`< 600px` wide) layouts.

Run it on macOS Desktop with live hot-reloading and custom app branding:

```bash
mix vitro.run examples/vitro_showcase.exs \
  --hot-reload \
  --width 1120 \
  --height 720 \
  --name "Vitro Studio" \
  --icon "sf:bolt.fill:#38BDF8"
```

Key flags on `mix vitro.run`:

- `--hot-reload` — Starts `Vitro.HotReload`, watching your `.ex`/`.exs` files and re-rendering on save while preserving application state.
- `--width <px>` / `--height <px>` — Initial viewport dimensions (default `800` × `600`).
- `--name <string>` — Sets the macOS menu bar application name (`"Quit <name>"`) and passes `app_name` into `init/1` opts.
- `--icon <spec>` — Sets the Dock icon at launch and passes `app_icon` into `init/1` opts. Supported icon specs:
  - `"default"` — Vitro's built-in 512×512 Retina crystal V icon.
  - `"sf:<symbol>[:#RRGGBB]"` — Squircle Dock icon with an Apple SF Symbol and optional hex tint (e.g., `"sf:bolt.fill:#38BDF8"`, `"sf:flame.fill:#F97316"`).
  - `"/path/to/icon.png"` (or `.icns` / `.jpg`) — Local image file path.

You can also change `app_name` and `app_icon` live at runtime via `window(app_name: ..., app_icon: ...)` — try the **App Identity & Dock Icon** card inside the `Forms & Controls` tab of `examples/vitro_showcase.exs`.

---

## 5. Running in the iOS Simulator (`mix vitro.ios`)

If Xcode and an iOS Simulator runtime are installed on macOS, launch any `Vitro.App` module or `.exs` script in the Simulator with:

```bash
mix vitro.ios examples/vitro_showcase.exs
```

Optional flags:

- `--device <uuid_or_name>` — Target a specific simulator (defaults to an already-booted simulator, or `"iPhone 17 Pro"`).
- `--port <port>` — Localhost TCP port for the simulator bridge (default `47891`).

`mix vitro.ios` ensures `priv/vitro_macos_nif.so` is compiled, builds and signs `priv/VitroIOSHost.app` via `c_src/ios/build_ios_sim.sh` if missing, boots the Simulator, installs the host app, and streams protocol batches over TCP (`127.0.0.1:47891`).

---

## 6. Build an Interactive App from Scratch

Save the following module in `examples/quick_notes.exs` (or inside `lib/` of a `mix vitro.new` project) and run it with `mix vitro.run examples/quick_notes.exs --hot-reload`:

```elixir
defmodule QuickNotesApp do
  use Vitro.App

  import Vitro.UI

  alias Vitro.Theme
  alias Vitro.Widgets

  @impl true
  def init(opts) do
    %{
      draft: "",
      items: ["Read Vitro UI guide", "Run headless ExUnit tests"],
      dark: true,
      app_name: Keyword.get(opts, :app_name) || "QuickNotes"
    }
  end

  @impl true
  def render(state) do
    theme = if state.dark, do: Theme.dark(), else: Theme.light()

    window(
      [
        key: :main_window,
        title: "#{state.app_name} (#{length(state.items)})",
        app_name: state.app_name,
        width: 560.0,
        height: 440.0,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :md),
        direction: :column,
        background_color: Theme.color(theme, :background)
      ],
      [
        row([key: :header, align: :center, justify: :space_between], [
          row([key: :title_row, align: :center, gap: 8.0], [
            text("QuickNotes",
              key: :heading,
              font_size: Theme.font_size(theme, :title),
              font_weight: :bold,
              color: Theme.color(theme, :text)
            ),
            Widgets.badge("#{length(state.items)} items",
              key: :count_badge,
              variant: :primary,
              theme: theme
            )
          ]),
          Widgets.switch(state.dark,
            key: :theme_switch,
            label: "Dark",
            on_change: :toggle_theme,
            theme: theme
          )
        ]),
        Widgets.divider(key: :header_div, theme: theme),
        row([key: :composer_row, gap: Theme.space(theme, :sm), align: :center], [
          text_input(
            key: :draft_input,
            value: state.draft,
            placeholder: "Add a task...",
            flex_grow: 1.0,
            height: 36.0,
            padding: {8.0, 12.0},
            border_radius: 8.0,
            border_width: 1.0,
            border_color: Theme.color(theme, :border),
            background_color: Theme.color(theme, :surface),
            color: Theme.color(theme, :text),
            on_change: :draft_changed
          ),
          Widgets.button("Add",
            key: :add_btn,
            variant: :primary,
            on_click: :add_item,
            theme: theme
          )
        ]),
        Widgets.card(
          [key: :items_card, theme: theme, flex_grow: 1.0, gap: Theme.space(theme, :sm)],
          Enum.with_index(state.items, fn item, idx ->
            row(
              [key: {:item_row, idx}, align: :center, justify: :space_between, gap: 8.0],
              [
                text("• #{item}",
                  key: {:item_text, idx},
                  font_size: Theme.font_size(theme, :md),
                  color: Theme.color(theme, :text)
                ),
                Widgets.button("Done",
                  key: {:done_btn, idx},
                  variant: :ghost,
                  on_click: {:remove_item, idx},
                  theme: theme
                )
              ]
            )
          end)
        )
      ]
    )
  end

  @impl true
  def handle_event(:draft_changed, %{data: %{text: text}}, state) do
    %{state | draft: text}
  end

  def handle_event(:add_item, _event, state) do
    trimmed = String.trim(state.draft)

    if trimmed == "" do
      state
    else
      %{state | items: state.items ++ [trimmed], draft: ""}
    end
  end

  def handle_event({:remove_item, idx}, _event, state) do
    %{state | items: List.delete_at(state.items, idx)}
  end

  def handle_event(:toggle_theme, _event, state) do
    %{state | dark: not state.dark}
  end

  def handle_event(_tag, _event, state), do: state
end
```

### Testing It Headlessly (`ExUnit`)

Because `Vitro.Runtime` separates your pure-Elixir UI state from OS rendering, you can test every event and rendered node deterministically with `Vitro.Driver.Memory`:

```elixir
defmodule QuickNotesAppTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Memory
  alias Vitro.Protocol.Event
  alias Vitro.Runtime

  test "adds a task and updates rendered tree" do
    {:ok, driver} = start_supervised(Memory)

    {:ok, runtime} =
      start_supervised(
        {Runtime,
         app: QuickNotesApp,
         driver: driver,
         viewport: {560.0, 440.0},
         frame_interval_ms: 0}
      )

    draft_id =
      driver
      |> Memory.snapshot()
      |> Map.fetch!(:nodes)
      |> Enum.find_value(fn {id, node} ->
        if node.type == :text_input, do: id
      end)

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :text_changed,
        node_id: draft_id,
        data: %{text: "Ship v0.1.0"}
      })

    add_text_id =
      driver
      |> Memory.snapshot()
      |> Map.fetch!(:nodes)
      |> Enum.find_value(fn {id, node} ->
        if Map.get(node.props, :content) == "Add", do: id
      end)

    {:ok, add_text_node} = Memory.get_node(driver, add_text_id)

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: add_text_node.parent,
        data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
      })

    assert "Ship v0.1.0" in Runtime.app_state(runtime).items
  end
end
```

---

## 7. Next Steps

- **[CLI Reference](cli_reference.md)** — Every `mix vitro.*` task, flag, alias, and default.
- **[UI DSL, Layout, Widgets & Canvas](ui_and_widgets.md)** — Full widget catalog, Flexbox guide, `Vitro.Canvas`, `Vitro.Form`, `Vitro.Animation`, and `Vitro.Router`.
- **[Stateful Components, OTP & Concurrency](components_and_otp.md)** — Supervised `Vitro.Component`, `Vitro.Async`, `Vitro.Store`, and `Vitro.PubSub`.
- **[Desktop Integrations, OAuth2 & Accessibility](desktop_and_auth.md)** — Native dialogs, system tray, multi-window apps, OAuth2, and accessibility.
- **[Testing, Debugging & Performance](testing_and_debugging.md)** — `Vitro.DevTools`, `Vitro.Telemetry`, and frame/memory optimization.
- **[Desktop Packaging & Mobile Builds](packaging_and_mobile.md)** — Shipping `.app`, `.AppDir`, Windows portable, iOS, and Android bundles.
