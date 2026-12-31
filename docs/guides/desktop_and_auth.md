# Desktop Integration, Tray, Multi-Window, Auth, and Accessibility

Vitro ships pure-Elixir desktop abstractions and native OS integrations for dialogs, clipboard, keyboard shortcuts, native menus, system tray items, multi-window orchestration, system-browser OAuth 2.0 + deep-links, and semantic accessibility. Every external OS dependency sits behind an explicit Elixir `@behaviour` with an in-memory backend for deterministic `ExUnit` testing.

> **See also:** [UI DSL & Widgets](ui_and_widgets.md) · [Testing, Debugging & Performance](testing_and_debugging.md) · [Packaging & Mobile](packaging_and_mobile.md)

---

## 1. Native Dialogs, Clipboard, Shortcuts & Menus (`Vitro.Desktop`)

### Keyboard Shortcuts & Declarative Menus

`Vitro.Desktop` provides wire-protocol modifier bitmasks (`:shift = 0x01`, `:ctrl = 0x02`, `:alt = 0x04`, `:meta | :super | :cmd = 0x08`) and declarative menu specifications:

```elixir
alias Vitro.Desktop

# Build shortcut bindings and match against :key_down event payloads
bindings = [
  Desktop.shortcut({?s, [:cmd]}, :save_doc),
  Desktop.shortcut({?k, [:cmd, :shift]}, :open_palette)
]

case Desktop.match_shortcut(bindings, event.data.key_code, event.data.modifiers) do
  {:ok, action} -> handle_action(action, state)
  :error -> state
end

# Declarative menu bar and context menu specs
menu =
  Desktop.menu_bar([
    Desktop.menu("File", [
      Desktop.menu_item("Open...", action: :open_file, shortcut: "Cmd+O"),
      Desktop.menu_item("Save", action: :save_file, shortcut: "Cmd+S"),
      Desktop.separator(),
      Desktop.menu_item("Read-Only", action: :toggle_ro, checked: state.read_only, disabled: false)
    ])
  ])

ctx_menu =
  Desktop.context_menu([
    Desktop.menu_item("Copy", action: :copy),
    Desktop.separator(),
    Desktop.menu_item("Delete", action: :delete)
  ])
```

You can also inspect modifier flags directly with `Desktop.modifiers/1` and `Desktop.has_modifier?/2`, and build declarative dialog specs with `Desktop.open_file_dialog/1`, `Desktop.save_file_dialog/1`, and `Desktop.alert/2`.

### Clipboard (`Vitro.Desktop.Clipboard`)

`Vitro.Desktop.Clipboard` defines two callbacks:
- `read(server) :: {:ok, String.t()} | {:error, term()}`
- `write(server, text) :: :ok | {:error, term()}`

Built-in backends:

- **`Vitro.Desktop.Clipboard.MacOS`**: Uses `pbpaste` (`read/1`) and `pbcopy` (`write/2`), validating against NUL bytes and passing text safely as a positional shell argument without interpolation.
- **`Vitro.Desktop.Clipboard.Memory`**: In-memory `GenServer` for deterministic tests (`start_link(initial: "...")`, `read/1`, `write/2`).

```elixir
# Production (macOS)
:ok = Vitro.Desktop.Clipboard.MacOS.write("hello from vitro")
{:ok, "hello from vitro"} = Vitro.Desktop.Clipboard.MacOS.read()

# Testing
{:ok, clip} = Vitro.Desktop.Clipboard.Memory.start_link(initial: "seed")
:ok = Vitro.Desktop.Clipboard.Memory.write(clip, "copied")
{:ok, "copied"} = Vitro.Desktop.Clipboard.Memory.read(clip)
```

### Native File Dialogs & Alerts (`Vitro.Desktop.Dialogs`)

`Vitro.Desktop.Dialogs` defines three callbacks:
- `open_file(server, opts) :: {:ok, String.t() | [String.t()]} | :cancel | {:error, term()}`
- `save_file(server, opts) :: {:ok, String.t()} | :cancel | {:error, term()}`
- `alert(server, opts_or_title) :: {:ok, String.t()} | :cancel | {:error, term()}`

#### macOS Native Cocoa Backend (`Vitro.Desktop.Dialogs.MacOS`)

`Vitro.Desktop.Dialogs.MacOS` checks `native_helper_path/0` for the compiled Cocoa helper `priv/vitro_macos_dialogs` (built by `mix vitro.compile_native` from `c_src/macos/vitro_macos_dialogs.m` using `NSOpenPanel`, `NSSavePanel`, and `NSAlert`). When `priv/vitro_macos_dialogs` is absent, it falls back automatically to safely escaped `osascript` (`build_open_file_script/1`, `build_save_file_script/1`, `build_alert_script/1`, `applescript_string/1`).

```elixir
alias Vitro.Desktop.Dialogs.MacOS

case MacOS.open_file(title: "Choose Image", filters: ["png", "jpg"], multiple: false) do
  {:ok, path} -> load_image(path)
  :cancel -> :noop
  {:error, reason} -> log_error(reason)
end

{:ok, save_path} = MacOS.save_file(title: "Export Report", default_name: "report.pdf")
{:ok, button} = MacOS.alert("Delete Item?", message: "This cannot be undone.", kind: :warning, buttons: ["Delete", "Cancel"])
```

Common options:
- `open_file`: `:title`, `:default_path`, `:filters` (extension list), `:multiple` (`boolean()`), `:directories` (`boolean()`)
- `save_file`: `:title`, `:default_path`, `:default_name`
- `alert`: `:title`, `:message`, `:kind` (`:info | :warning | :error | :critical`), `:buttons` (up to 3 labels, default `["OK"]`)

#### Linux & Windows Backends

While native windowing, rendering, and branding run through `Vitro.Driver.Linux` (`priv/vitro_linux_host` / GTK4) and `Vitro.Driver.Windows` (`priv/vitro_windows_host.exe` / Win32), Vitro keeps `Vitro.Desktop.Dialogs` and `Vitro.Desktop.Clipboard` as clean `@behaviour` modules. Built-in implementations shipped today are `MacOS` and `Memory`; on Linux or Windows, inject a custom module implementing `@behaviour Vitro.Desktop.Dialogs` / `@behaviour Vitro.Desktop.Clipboard` (or use `Memory` in headless tests and development).

#### Deterministic Dialog Testing (`Vitro.Desktop.Dialogs.Memory`)

```elixir
alias Vitro.Desktop.Dialogs

{:ok, dlg} =
  Dialogs.Memory.start_link(
    open_file: {:ok, "/tmp/demo.txt"},
    save_file: {:ok, "/tmp/out.txt"},
    alert: {:ok, "Confirm"}
  )

# Queue one-shot responses (FIFO) or configure persistent responses/callbacks
:ok = Dialogs.Memory.push_response(dlg, :open_file, :cancel)
:ok = Dialogs.Memory.set_response(dlg, :alert, fn opts -> {:ok, List.first(opts.buttons)} end)

:cancel = Dialogs.Memory.open_file(dlg, title: "First Open")
{:ok, "/tmp/demo.txt"} = Dialogs.Memory.open_file(dlg, title: "Second Open")

# Inspect normalized invocation history
[{:open_file, %{title: "First Open"}}, {:open_file, %{title: "Second Open"}}] =
  Dialogs.Memory.history(dlg)
```

---

## 2. System Tray (`Vitro.Tray`)

`Vitro.Tray` provides `tray_item/1` to declare a menu bar / system tray item and a `@behaviour` (`set_title/2`, `set_symbol/2`, `set_menu/2`, `get_state/1`, `subscribe/2`) implemented by `Vitro.Tray.Memory` for headless testing and development:

```elixir
alias Vitro.Desktop
alias Vitro.Tray

item =
  Tray.tray_item(
    title: "Vitro",
    symbol: "bolt.fill",
    tooltip: "Vitro Background Agent",
    on_click: :tray_toggled,
    menu: [
      Desktop.menu_item("Open Studio", action: :open_studio),
      Desktop.separator(),
      Desktop.menu_item("Quit", action: :quit)
    ]
  )

{:ok, tray} = Tray.Memory.start_link(item: item)
:ok = Tray.Memory.subscribe(tray, self())
:ok = Tray.Memory.set_title(tray, "Syncing...")
:ok = Tray.Memory.simulate_click(tray)

receive do
  {:tray_click, :tray_toggled} -> :ok
end
```

---

## 3. Multi-Window Orchestration (`Vitro.WindowManager`)

`Vitro.WindowManager` is an OTP `GenServer` + `DynamicSupervisor` that hosts independent `Vitro.Runtime` window processes, monitors them for automatic `:DOWN` cleanup, and broadcasts messages across all open windows.

```elixir
alias Vitro.Driver.Memory
alias Vitro.WindowManager

{:ok, wm} = WindowManager.start_link(name: MyApp.Windows)
{:ok, drv_main} = Memory.start_link()
{:ok, drv_prefs} = Memory.start_link()

{:ok, main_pid} =
  WindowManager.open_window(wm, :main,
    app: MyApp.MainWindow,
    driver_mod: Memory,
    driver: drv_main,
    viewport: {1024.0, 720.0}
  )

{:ok, prefs_pid} =
  WindowManager.open_window(wm, :preferences,
    app: MyApp.PrefsWindow,
    driver_mod: Memory,
    driver: drv_prefs,
    viewport: {520.0, 420.0}
  )

[:main, :preferences] = WindowManager.list_windows(wm)
{:ok, ^prefs_pid} = WindowManager.get_window(wm, :preferences)

# Broadcast an arbitrary message to every active window's Vitro.Runtime (calls handle_info/2)
:ok = WindowManager.broadcast(wm, {:theme_changed, :dark})

# Close a specific window cleanly
:ok = WindowManager.close_window(wm, :preferences)
```

Opening a duplicate `window_id` that is already alive returns `{:error, :already_open}`. If a window process exits or crashes, `WindowManager` removes it from its registry automatically via its `:DOWN` monitor.

---

## 4. OAuth 2.0 & System Browser Deep-Links (`Vitro.Auth`)

Desktop and mobile apps authenticate securely via the user's system browser rather than embedded WebViews, returning to the app via a custom URL scheme (e.g. `myapp://callback`) or localhost redirect.

### CSRF State, Authorize URLs & Callback Parsing

```elixir
alias Vitro.Auth

# 1. Generate a cryptographically strong URL-safe CSRF token (default 32 random bytes)
state = Auth.generate_state()

# 2. Build the OAuth 2.0 authorization URL
auth_url =
  Auth.build_authorize_url("https://auth.example.com/oauth/authorize", %{
    client_id: "my_vitro_client",
    redirect_uri: "myapp://callback",
    response_type: "code",
    scope: "read:profile",
    state: state
  })

# 3. Open in the user's system browser (validates http/https URL & rejects control chars)
:ok = Auth.Browser.System.open_url(auth_url)

# 4. Handle the incoming deep-link or localhost callback URL and validate CSRF state
case Auth.parse_callback_url(callback_url, state) do
  {:ok, %{code: code, state: ^state, params: _all_params}} ->
    exchange_code_for_token(code)

  {:error, :state_mismatch} ->
    {:error, :csrf_rejected}

  {:error, {:oauth_error, err, description}} ->
    {:error, {err, description}}

  {:error, :missing_code} ->
    {:error, :invalid_callback}
end
```

### URL Safety & Browser Backends (`Vitro.Auth.Browser`)

- **`Vitro.Auth.validate_url/1`**: Allows only `http://` and `https://` URLs with a non-empty host, rejecting empty strings, NUL bytes, whitespace, newlines, and unsafe schemes such as `javascript:` or `file://`.
- **`Vitro.Auth.Browser.System`**: Uses `open` on macOS, `xdg-open` on Linux, and `cmd /c start "" <url>` on Windows (`command_for_os/2`).
- **`Vitro.Auth.Browser.Memory`**: In-memory `GenServer` implementing `Vitro.Auth.Browser` that validates URLs via `Auth.validate_url/1` and records opened URLs for tests (`opened_urls/1`, `clear/1`).

```elixir
{:ok, browser} = Auth.Browser.Memory.start_link()
:ok = Auth.Browser.Memory.open_url(browser, auth_url)
[^auth_url] = Auth.Browser.Memory.opened_urls(browser)
{:error, {:invalid_url_scheme, "javascript"}} = Auth.Browser.Memory.open_url(browser, "javascript:alert(1)")
```

When packaging for iOS or Android with `Vitro.Mobile.Packager`, pass `url_scheme: "myapp"` so `Info.plist` (`CFBundleURLTypes`) and `AndroidManifest.xml` (`<intent-filter>`) register your deep-link scheme automatically (see [Packaging & Mobile](packaging_and_mobile.md)).

---

## 5. Accessibility (`a11y_*`, VoiceOver, Tab Focus & WCAG Auditing)

### Semantic Node Properties & Native macOS VoiceOver (`AXPress`)

Set `:a11y_role` and `:a11y_label` on custom clickable `:view` controls, headings, images, and inputs:

```elixir
row(
  [
    key: :save_btn,
    padding: {8.0, 16.0},
    border_radius: 8.0,
    background_color: Theme.color(theme, :primary),
    a11y_role: :button,
    a11y_label: "Save Document",
    on_click: :save
  ],
  [text("Save", color: Theme.color(theme, :primary_text))]
)
```

Supported `:a11y_role` values mapped natively on macOS AppKit (`c_src/macos/appkit_driver.m`):
- `:button` → `NSAccessibilityButtonRole` (leaf element)
- `:checkbox` → `NSAccessibilityCheckBoxRole` (leaf element)
- `:heading` / `:text` → `NSAccessibilityStaticTextRole` (leaf element)
- `:textbox` → `NSAccessibilityTextFieldRole` (leaf element)
- `:image` → `NSAccessibilityImageRole` (leaf element)
- `:list` → `NSAccessibilityListRole`
- `:dialog` → `NSAccessibilitySheetRole`
- `:scroll_area` → `NSAccessibilityScrollAreaRole`
- fallback → `NSAccessibilityGroupRole`

On macOS, `VitroFlippedView` conforms to `<NSAccessibilityButton>`. When `a11y_role` is `:button` or `:checkbox`, `isAccessibilityElement` is `YES` and `accessibilityPerformPress` (`AXPress`) synthesizes primary `VITRO_EVENT_POINTER_DOWN` and `VITRO_EVENT_POINTER_UP` events at the view's center so VoiceOver and Switch Control users can trigger any Elixir `on_click` handler natively.

### Keyboard `Tab` / `Shift+Tab` Focus Cycling

`Vitro.Runtime` handles keyboard focus cycling automatically across enabled `:text_input` nodes in pre-order tree traversal:
- Pressing `Tab` (`key_code` `48` on macOS or `9` on X11/ASCII without `:shift`) advances focus (`focus_next/1`), skipping `disabled: true` inputs and wrapping from the last input back to the first.
- Pressing `Shift+Tab` (`modifiers` bit `0x01` set) moves focus backward (`focus_prev/1`), wrapping from the first input to the last.
- Inspect or drive focus programmatically in apps or tests via `Vitro.Runtime.focused_node/1`, `Vitro.Runtime.focus_next/1`, and `Vitro.Runtime.focus_prev/1`.

### Tree Extraction & WCAG 2.1 Contrast Auditing (`Vitro.Accessibility`)

`Vitro.Accessibility` operates on `%Vitro.Node{}` trees, `%Vitro.Reconciler.State{}` structs, or reconciler `nodes` maps—making it effortless to assert accessibility invariants in `ExUnit`:

```elixir
alias Vitro.Accessibility

# 1. Extract semantic tree (infers roles & labels when not explicitly set)
a11y_tree = Accessibility.extract_tree(root_node)
# %{role: :window, label: "Settings", focusable: false, disabled: false, children: [...]}

# 2. Audit for :missing_label and :low_contrast warnings
warnings = Accessibility.audit(root_node)
assert warnings == []

# 3. Direct WCAG 2.1 contrast math (1.0..21.0)
fg = {:rgba, 15, 23, 42, 255}
bg = {:rgba, 248, 250, 252, 255}
ratio = Accessibility.contrast_ratio(fg, bg)          # ~18.67
true = Accessibility.wcag_aa?(fg, bg)                 # >= 4.5 for normal text
true = Accessibility.wcag_aa?(fg, bg, large_text: true) # >= 3.0 for large text (>=18pt or >=14pt bold)
```

`Accessibility.audit/1` walks inherited `background_color` down the tree and reports:
- `%{type: :missing_label, ...}` when a `:text_input` lacks both an explicit label and a `:placeholder`, or a clickable `:view` lacks both an explicit label and descendant text content.
- `%{type: :low_contrast, ratio: ..., required: ..., fg: ..., bg: ...}` when `:text` or `:text_input` foreground `:color` against the effective background falls below WCAG 2.1 AA (`4.5:1` normal, `3.0:1` large text).
