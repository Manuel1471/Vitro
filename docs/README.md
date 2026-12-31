# Vitro Documentation Hub

Welcome to the Vitro documentation. Guides are organized by developer journey—from scaffolding your first app to shipping desktop/mobile bundles and implementing native drivers.

---

## 1. Start Here

- **[Getting Started](guides/getting_started.md)** — Prerequisites, creating a project with `mix vitro.new`, setting up native binaries (`mix vitro.setup` vs `mix vitro.compile_native`), running with `--hot-reload`, `--name`, and `--icon`, launching the iOS Simulator, and building an interactive app from scratch.
- **[CLI Reference](guides/cli_reference.md)** — Exhaustive reference for every `mix vitro.*` task (`vitro.new`, `vitro.setup`, `vitro.compile_native`, `vitro.run`, `vitro.ios`, `vitro.build`, `vitro.mobile`), including exact switches, aliases, types, defaults, and examples.

## 2. Building Apps

- **[UI DSL, Layout, Widgets & Canvas](guides/ui_and_widgets.md)** — `Vitro.UI` primitives, live window branding (`title`, `app_name`, `app_icon`), Flexbox layout rules, native visual polish (`vibrancy`, `background_gradient`, `animate_ms`, SF Symbols), `Vitro.Theme`, `Vitro.Widgets`, `Vitro.Widgets.Advanced`, `Vitro.VirtualList`, `Vitro.Form`, `Vitro.Canvas`, `Vitro.Animation`, and `Vitro.Router`.
- **[Stateful Components, OTP & Concurrency](guides/components_and_otp.md)** — `Vitro.Component` lifecycle and crash isolation under `DynamicSupervisor`, race-free `Vitro.Async` tasks, `Vitro.Store` (ETS/DETS), `Vitro.PubSub`, and O(1) list virtualization.
- **[Desktop Integrations, OAuth2 & Accessibility](guides/desktop_and_auth.md)** — Native file/alert dialogs and clipboard (`Vitro.Desktop`), `Vitro.Tray`, `Vitro.WindowManager`, OAuth2 + system browser deep-link flows (`Vitro.Auth`), and accessibility (`a11y_role`, `a11y_label`, `Tab`/`Shift+Tab` focus cycling, and `Vitro.Accessibility` WCAG 2.1 auditing).
- **[Native Plugins & Channels](guides/native_plugins.md)** — Isolating OS SDK access (Face ID, Keychain, Haptics, Share, Device Info) behind `Vitro.Channel` and `VITRO_PLUGIN_ABI_VERSION 1`, writing custom Elixir/C/Swift/Kotlin plugins, and deterministic `ExUnit` testing with `Vitro.Channel.Transport.Memory`.

## 3. Testing, Debugging & Performance

- **[Testing, Debugging & Performance](guides/testing_and_debugging.md)** — Deterministic headless `ExUnit` testing (`Vitro.Driver.Memory`, `Vitro.Auth.Browser.Memory`, `Vitro.Desktop` memory backend), live inspection with `Vitro.DevTools` (`Inspector`, `Profiler`, `Overlay`), `Vitro.Telemetry`, and memory/frame-budget optimization practices.

## 4. Shipping Desktop & Mobile

- **[Desktop Packaging & Mobile Builds](guides/packaging_and_mobile.md)** — Distributable desktop bundles (`Vitro.Packager`, `mix vitro.build`, ERTS VM tuning, OTP app stripping), precompiled native binaries (`Vitro.Precompiled`, `mix vitro.setup`), live iOS Simulator runs (`mix vitro.ios`), and offline iOS/Android bundles (`Vitro.Mobile.Packager`, `mix vitro.mobile`, `embed_erts_ios.sh`, `embed_erts_android.sh`).

## 5. Internals & Specifications

- **[Architecture Guide](architecture.md)** — End-to-end runtime data flow, incremental reconciler, Flexbox solver, lock-free `TextMetrics.Cache.Handle`, zero-copy `iodata` Port IPC, CoreText/AppKit caching, and native branding.
- **[Native Primitives Specification (v1)](spec/primitives.md)** — Complete schema for all 7 native primitives (`:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas`).
- **[Binary Wire Protocol Specification (v1)](spec/protocol.md)** — Big-Endian framing, batch opcodes, property value types, and event payloads.
- **[Frozen C ABI v1 Specification](spec/c_abi_v1.md)** — `VITRO_ABI_VERSION 1` C header contract (`c_src/vitro_driver.h`, `c_src/vitro_protocol.h`).
- **[Writing a Platform Driver](guides/writing_a_driver.md)** — How to build and wire a new OS driver against `Vitro.Driver` and the C ABI v1.

---

## Project Links

- [Main README](../README.md)
- [Contributing Guide](../CONTRIBUTING.md)
- [Changelog](../CHANGELOG.md)
- [Roadmap](../ROADMAP.md)
