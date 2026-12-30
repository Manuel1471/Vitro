# Vitro

Vitro is a cross-platform UI library for building native desktop and mobile applications in Elixir — without Electron, WebViews, or a browser runtime. Designed to feel right at home in the BEAM ecosystem, Vitro brings Elixir's concurrency and fault tolerance to fast, lightweight native interfaces.

---

## Architecture & Key Features

Vitro keeps **90%+ of the framework in pure Elixir** and talks to thin, stateless OS drivers over a frozen C ABI (`VITRO_ABI_VERSION 1`) using **7 native UI primitives** (`:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas`):

- **Zero External Dependencies:** `deps: []` in `mix.exs` — compiles and runs tests completely offline.
- **Incremental Reconciler (`Vitro.Reconciler`):** `O(1)` `:memo` subtree skip, `O(n)` keyed/unkeyed matching, `O(n log n)` LIS minimal child moves, and selective layout dirty-tracking.
- **Pure-Elixir Flexbox Layout & Performance (`Vitro.Layout`):** `:column` / `:row`, `flex_grow` / `flex_shrink`, `justify`, `align`, `padding` / `margin` / `gap`, `:absolute` positioning, `O(1)` dirty-ancestor skipping & subtree shifting, lock-free ETS + `:atomics` `Vitro.TextMetrics.Cache`, **single-batch `TextMetrics` pre-warming** (at most 1 measurer/NIF boundary call per frame for all dirty `:text` nodes), and **ultra-compact Desktop ERTS VM tuning** (`Vitro.Packager.desktop_vm_args/0`).
- **OTP Fault Tolerance & Multi-Window (`Vitro.Runtime`, `Vitro.Component`, `Vitro.WindowManager`):** Stateful components run in supervised `Vitro.Runtime.ComponentServer` processes under a `DynamicSupervisor` with **component render memoization** (`O(1)` skip when `props` and `state` are unchanged). Crashed components restart and heal automatically without closing the window or losing sibling state. `Vitro.WindowManager` manages multiple independent windows with `:DOWN` auto-cleanup and broadcast support.
- **Ergonomic UI, Widgets, Forms & 2D Canvas:** Function-based `Vitro.UI` DSL, `:light` / `:dark` `Vitro.Theme`, `Vitro.Widgets` & `Vitro.Widgets.Advanced` (`data_table/3`, `rich_text/2`, `date_picker/2`, `color_picker/2`), `Vitro.VirtualList` (`O(1)` windowing for 100k+ rows), `Vitro.Form` (immutable rule-based validation), `Vitro.Canvas` (zero-copy `iodata` Big-Endian 2D opcodes `clear`, `fill_rect`, `fill_rounded_rect`, `stroke_rect`, `fill_circle`, `stroke_line` + `gradient/2`), `Vitro.Animation` (`Tween` + semi-implicit Euler `Spring`), `Vitro.Router`, `Vitro.Desktop`, `Vitro.Tray`, `Vitro.HotReload`, and `Tab` / `Shift+Tab` keyboard focus cycling.
- **Native Visual & GPU Polish:** Supports `vibrancy` (`NSVisualEffectView` / `UIVisualEffectView`), SF Symbols (`symbol`, `symbol_color`), GPU linear gradients (`background_gradient`), precision typography (`tabular_nums`, `letter_spacing`, `text_overflow: "ellipsis"`), `focus_ring_color`, and GPU-accelerated property transitions (`animate_ms`).
- **BEAM Superpowers:** `Vitro.DevTools.Inspector`, `Profiler`, & `Overlay`, `Vitro.Store` (ETS + optional DETS), `Vitro.Async` (monotonic generation tokens), `Vitro.PubSub`, and `Vitro.Accessibility` (semantic tree extraction + WCAG 2.1 contrast auditing).
- **Multiplatform Desktop & Mobile:**
  - **macOS:** Working AppKit host (`priv/vitro_macos_host`) + CoreText NIF (`priv/vitro_macos_nif.so`)
  - **iOS Simulator:** UIKit host (`priv/VitroIOSHost.app`) via `mix vitro.ios` with Safe Area & mobile lifecycle/gesture support
  - **Headless Testing:** `Vitro.Driver.Memory` for deterministic `ExUnit` verification
  - **Linux (GTK4/Pango/Cairo), Windows (Win32/DirectWrite/GDI), iOS (UIKit), Android (JNI/ALooper):** `Vitro.Driver` modules and C/Obj-C drivers implemented against frozen C ABI v1 (`Vitro.Driver.Platform`, `Vitro.Mobile.Lifecycle`, `Vitro.Mobile.Gesture`, `Vitro.Packager`).

---

## Verified Benchmark Highlights

Measured on Elixir 1.18.4 / OTP 28 via `mix run bench/phase1_bench.exs` (`Vitro.Reconciler` + `Vitro.Layout` + `Vitro.Protocol` + `Vitro.Driver.Memory` full incremental pipeline on 1,000-node trees, 120 Hz budget target `< 2.0 ms`):

| Benchmark (1,000 Nodes) | Avg (ms) | P95 (ms) | Throughput |
| --- | ---: | ---: | ---: |
| Partial leaf visual update | **0.471 ms** | 0.498 ms | 2,122.7 ops/s |
| Partial leaf layout update | **0.571 ms** | 0.576 ms | 1,750.9 ops/s |
| Memoized subtree skip | **0.163 ms** | 0.256 ms | 6,144.0 ops/s |

All 1,000-node partial update benchmarks run in **`< 0.6 ms`**, well inside a 120 Hz (`8.3 ms`) frame budget.

---

## Quickstart

Compile Elixir and the native macOS CoreText NIF + AppKit host:

```bash
mix compile
mix vitro.compile_native
mix test
```

Run the responsive cross-platform showcase application (`VitroShowcaseApp`) on macOS Desktop with live hot-reloading or in the iPhone Simulator:

```bash
# Desktop (macOS AppKit, 1120x720 with hot reload)
mix vitro.run examples/vitro_showcase.exs --hot-reload --width 1120 --height 720

# Mobile (iOS Simulator)
mix vitro.ios examples/vitro_showcase.exs
```

Run benchmarks, package a desktop bundle, or check mobile toolchains:

```bash
mix run bench/ram_and_stress_bench.exs
mix run bench/release_rss_bench.exs
mix vitro.build --target macos --name "MyApp" --app MyApp --dry-run
mix vitro.mobile --ios --android --check
```

---

## Documentation & Links

- **Roadmap:** [ROADMAP.md](ROADMAP.md)
- **Architecture:** [docs/architecture.md](docs/architecture.md)
- **Specifications:**
  - [Native Primitives (v1)](docs/spec/primitives.md)
  - [Binary Wire Protocol (v1)](docs/spec/protocol.md)
  - [Frozen C ABI v1 Specification](docs/spec/c_abi_v1.md)
- **Guides:**
  - [Getting Started](docs/guides/getting_started.md)
  - [Stateful Components, OTP & Concurrency](docs/guides/components_and_otp.md)
  - [Writing a Platform Driver](docs/guides/writing_a_driver.md)
  - [Desktop Packaging & Mobile Builds](docs/guides/packaging_and_mobile.md)
- **Examples & Benchmarks:** [examples/](examples/), [bench/](bench/)
