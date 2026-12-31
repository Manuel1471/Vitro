# Vitro

**Native desktop and mobile UI for Elixir & the BEAM — without Electron, WebViews, or external dependencies.**

Vitro is a cross-platform native UI framework written **90%+ in pure Elixir**. Instead of embedding Chromium or a JavaScript bridge, Vitro runs your UI state, Flexbox layout, incremental reconciliation, and OTP supervision inside the BEAM and drives thin, stateless OS backends over a frozen C ABI (`VITRO_ABI_VERSION 1`) with **7 native primitives** (`:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas`).

- **Zero External Dependencies:** `deps: []` in `mix.exs` — compiles, tests, and packages offline using only Elixir and Erlang/OTP (`~> 1.18` / OTP 28).
- **OTP Fault Tolerance:** Stateful components run in supervised `Vitro.Runtime.ComponentServer` processes under a `DynamicSupervisor`. Crashed subtrees restart and heal automatically without closing the window or losing sibling state.
- **Sub-Millisecond Incremental Pipeline:** `O(1)` `:memo` subtree skips, `O(n log n)` LIS child reconciliation, single-batch text metric pre-warming, lock-free ETS + `:atomics` text cache handles, and zero-copy `iodata` over Erlang Ports.
- **Native OS Look & Feel:** Hardware-backed AppKit/CoreText, GTK4/Pango, Win32/DirectWrite, UIKit, and Android NDK drivers with vibrancy, SF Symbols, GPU linear gradients, animations, native file/alert dialogs, system tray, and accessibility (`AXPress`, `Tab`/`Shift+Tab` focus navigation, WCAG 2.1 auditing).

---

## Platform Support Matrix

| Platform | Native Stack | Status | Packaging / Workflow |
| --- | --- | --- | --- |
| **macOS** | AppKit + CoreText NIF + Cocoa Dialogs (`priv/vitro_macos_host`, `priv/vitro_macos_nif.so`, `priv/vitro_macos_dialogs`) | Full live desktop + CI verified (`macos-15`) | `mix vitro.run`, `mix vitro.setup`, `mix vitro.compile_native`, `mix vitro.build --target macos` (`.app`) |
| **Linux** | GTK4 + Pango/Cairo (`c_src/linux/`, `priv/vitro_linux_host`, `priv/vitro_linux_nif.so`) | Driver + NIF implemented & CI verified (`ubuntu-latest`) | `make -C c_src/linux all`, `mix vitro.build --target linux` (`.AppDir`) |
| **Windows** | Win32 + DirectWrite/GDI (`c_src/windows/`, `priv/vitro_windows_host.exe`, `priv/vitro_windows_nif.dll`) | Driver + NIF implemented & CI verified (`windows-latest` MSYS2 `UCRT64`) | `make -C c_src/windows all`, `mix vitro.build --target windows` (Per-Monitor DPI Aware v2 portable dir) |
| **iOS** | UIKit (`c_src/ios/`, `priv/VitroIOSHost.app`, `libvitro_ios.a`) | Live iOS Simulator bridge + offline `--disable-jit` W^X bundle | `mix vitro.ios`, `mix vitro.mobile --ios --package`, `c_src/ios/embed_erts_ios.sh` |
| **Android** | Android NDK / JNI / ALooper (`c_src/android/`) | Native driver + offline Gradle/NDK bundle | `mix vitro.mobile --android --check\|--build\|--package`, `c_src/android/embed_erts_android.sh` |
| **Headless (`ExUnit`)** | `Vitro.Driver.Memory` (pure Elixir) | Deterministic testing on every OS | `mix test` / `mix test --exclude macos` |

---

## 60-Second Quickstart

### Option A: Create a New Vitro Project

Scaffold a ready-to-run dark-mode desktop application with `mix vitro.new`:

```bash
mix vitro.new my_app
cd my_app
mix deps.get
mix test
mix vitro.run MyApp.App --hot-reload
```

### Option B: Run the Vitro Showcase from This Repository

1. **Install precompiled native binaries or compile locally on macOS:**

```bash
# Check local priv/ artifacts or download precompiled release binaries
mix vitro.setup --build-fallback

# Or compile the macOS CoreText NIF, AppKit host, and Cocoa dialogs directly
mix vitro.compile_native
```

2. **Verify the test suite:**

```bash
mix test
# Or run only platform-independent + headless tests on Linux/Windows/CI:
mix test --exclude macos
```

3. **Launch the responsive showcase with live hot-reloading, custom app name, and SF Symbol Dock icon:**

```bash
mix vitro.run examples/vitro_showcase.exs \
  --hot-reload \
  --width 1120 \
  --height 720 \
  --name "Vitro Studio" \
  --icon "sf:bolt.fill:#38BDF8"
```

4. **Launch the same showcase in the iPhone Simulator (macOS + Xcode):**

```bash
mix vitro.ios examples/vitro_showcase.exs
```

---

## Verified Benchmark Highlights

Measured on Elixir `1.18` / OTP `28` across `bench/perf_wave_bench.exs`, `bench/phase1_bench.exs`, and `bench/release_rss_bench.exs`:

| Metric | Measured Result | Benchmark / Source |
| --- | ---: | --- |
| **1,000-node partial visual update** (`Vitro.Runtime` end-to-end) | **0.520 ms** avg (`0.714 ms` p95) | `mix run bench/perf_wave_bench.exs` |
| **Memoized subtree skip** (1,000 nodes) | **0.163 ms** avg (`0.256 ms` p95) | `mix run bench/phase1_bench.exs` |
| **CoreText NIF 200-string warm batch** (4 font specs) | **0.802 ms** avg (`0.854 ms` p95) | `mix run bench/perf_wave_bench.exs` |
| **`Protocol.encode_batch/1`** (1,000 nodes) | **0.136 ms** avg (`0.205 ms` p95) | `mix run bench/perf_wave_bench.exs` |
| **Desktop ERTS RAM** (`MIX_ENV=prod` + `Vitro.Packager.desktop_vm_args/0`) | **52.48 MB** RSS | `mix run bench/release_rss_bench.exs` |
| **Test Suite & CI** | **149 tests, 0 failures** · **3/3 CI green** (macOS, Linux GTK4, Windows UCRT64) | `mix test` & `.github/workflows/ci.yml` |

---

## Documentation Map

Start in the **[Documentation Hub](docs/README.md)** or jump directly to the guide you need:

### Guides
- [Getting Started](docs/guides/getting_started.md) — Prerequisites, `mix vitro.new`, native setup, hot-reloading, iOS Simulator, and building your first interactive app.
- [CLI Reference](docs/guides/cli_reference.md) — Complete flag, default, and example reference for every `mix vitro.*` task.
- [UI DSL, Layout, Widgets & Canvas](docs/guides/ui_and_widgets.md) — `Vitro.UI`, Flexbox layout, visual props, `Vitro.Theme`, `Vitro.Widgets`, `Vitro.Widgets.Advanced`, `Vitro.VirtualList`, `Vitro.Form`, `Vitro.Canvas`, `Vitro.Animation`, and `Vitro.Router`.
- [Stateful Components, OTP & Concurrency](docs/guides/components_and_otp.md) — `Vitro.Component`, supervision & crash recovery, `Vitro.Async`, `Vitro.Store`, `Vitro.PubSub`, and `Vitro.VirtualList`.
- [Desktop Integrations, OAuth2 & Accessibility](docs/guides/desktop_and_auth.md) — Native dialogs & clipboard (`Vitro.Desktop`), `Vitro.Tray`, `Vitro.WindowManager`, `Vitro.Auth`, and `Vitro.Accessibility`.
- [Native Plugins & Channels](docs/guides/native_plugins.md) — `Vitro.Channel`, `Vitro.Plugin`, built-in starter plugins (`Haptics`, `SecureStorage`, `Biometrics`, `Share`, `DeviceInfo`), `VITRO_PLUGIN_ABI_VERSION 1` native handlers, and `Transport.Memory` testing.
- [Testing, Debugging & Performance](docs/guides/testing_and_debugging.md) — Headless `ExUnit` testing with `Vitro.Driver.Memory`, `Vitro.DevTools`, `Vitro.Telemetry`, and runtime performance tuning.
- [Desktop Packaging & Mobile Builds](docs/guides/packaging_and_mobile.md) — `mix vitro.build`, precompiled binaries, ERTS VM tuning, `mix vitro.mobile`, `mix vitro.ios`, and offline iOS/Android bundling.
- [Writing a Platform Driver](docs/guides/writing_a_driver.md) — Implementing `Vitro.Driver` backends against the frozen C ABI v1.

### Architecture & Specifications
- [Architecture Guide](docs/architecture.md) — Pure-Elixir runtime pipeline, reconciler, Flexbox engine, zero-copy port IPC, and native driver internals.
- [Native Primitives Specification (v1)](docs/spec/primitives.md) — The 7 UI primitives, tags, property schemas, and node lifecycle.
- [Binary Wire Protocol Specification (v1)](docs/spec/protocol.md) — Big-Endian frame layout, opcodes, value types, and event payloads.
- [Frozen C ABI v1 Specification](docs/spec/c_abi_v1.md) — `VITRO_ABI_VERSION 1` host/driver contract (`c_src/vitro_driver.h`, `c_src/vitro_protocol.h`).

### Project
- [Contributing](CONTRIBUTING.md) — Toolchain setup, coding conventions, C ASan/UBSan checks, and PR checklist.
- [Changelog](CHANGELOG.md) — Release history (`v0.1.0`).
- [Roadmap](ROADMAP.md) — Milestone tracker and architectural evolution.
