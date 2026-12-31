# Changelog

All notable changes to Vitro are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [0.1.0] - 2026-12-31

Initial release of **Vitro** — a cross-platform native desktop and mobile UI framework written in pure Elixir with zero external Hex dependencies (`deps: []`) and a frozen C ABI v1 (`VITRO_ABI_VERSION 1`).

### Added

- **Pure-Elixir Incremental UI Engine (`lib/vitro/`):**
  - `Vitro.Node` & `Vitro.Primitive` defining 7 native primitives (`:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, `:canvas`) with separated layout, visual, and event props.
  - `Vitro.Reconciler` with `O(1)` `:memo` subtree skip, `O(n)` keyed/unkeyed diffing, `O(n log n)` Longest Increasing Subsequence (LIS) minimal child moves, and selective layout dirty tracking.
  - `Vitro.Layout`, `Vitro.Layout.Style`, and `Vitro.Layout.Box` implementing pure-Elixir Flexbox (`row`/`column`, `flex_grow`/`flex_shrink`, `justify`/`align`, `padding`/`margin`/`gap`, `min_*`/`max_*`, percentages, `position: :absolute`), `O(1)` dirty-ancestor skipping & subtree shifting, and single-batch `TextMetrics` pre-warming with non-text dirty skip.
  - `Vitro.TextMetrics` & lock-free ETS/`:atomics` `Vitro.TextMetrics.Cache` with `%Vitro.TextMetrics.Cache.Handle{}` for zero-`GenServer.call` lookups, plus `Vitro.TextMetrics.MonospaceMeasurer` for deterministic headless tests.
- **OTP Runtime, Fault Tolerance & BEAM Superpowers:**
  - `Vitro.App`, `Vitro.Runtime`, and `Vitro.Runtime.ComponentServer` running stateful components under `DynamicSupervisor` with automatic crash recovery/rehydration, component render memoization, coalesced frame scheduling, event bubbling, `Tab`/`Shift+Tab` focus cycling, and `O(1)` `node_owners` skip when no components are mounted.
  - `Vitro.WindowManager` for multi-window orchestration with `:DOWN` auto-cleanup and message broadcasting.
  - `Vitro.Store` (ETS + optional DETS persistence), `Vitro.Async` (generation-token async tasks), `Vitro.PubSub`, `Vitro.Telemetry`, `Vitro.HotReload`, and `Vitro.DevTools` (`Inspector`, `Profiler`, `Overlay`).
- **Declarative DSL, Widgets, Canvas & Motion:**
  - `Vitro.UI` declarative DSL (`window`, `column`, `row`, `stack`, `box`, `text`, `text_input`, `image`, `scroll_view`, `canvas`, `component`, `spacer`).
  - `Vitro.Theme` (`light/0` and `dark/0` token sets), `Vitro.Widgets`, and `Vitro.Widgets.Advanced` (`data_table/3`, `rich_text/2`, `date_picker/2`, `color_picker/2`).
  - `Vitro.VirtualList` (`O(1)` visible window calculation for 100k+ row datasets), `Vitro.Form` (immutable rule-based validation), `Vitro.Canvas` (zero-copy `iodata` Big-Endian 2D opcodes + `gradient/2`), `Vitro.Animation` (`Tween` + sub-stepped semi-implicit Euler `Spring`), and `Vitro.Router`.
- **Desktop Integration, OAuth2 & Accessibility:**
  - `Vitro.Desktop` (declarative menus, file dialogs, alerts, clipboard) including `Vitro.Desktop.Dialogs.MacOS` backed by native Cocoa `priv/vitro_macos_dialogs` (with `osascript` fallback) and `Memory` test backends.
  - `Vitro.Tray` (system tray specification and runtime integration).
  - `Vitro.Auth` (`generate_state/0,1`, `build_authorize_url/2`, `parse_callback_url/2`, CSRF state validation, `Browser.System` and `Browser.Memory`).
  - `Vitro.Accessibility` semantic tree extraction and WCAG 2.1 contrast auditing, paired with native macOS `NSAccessibilityButton` (`AXPress`) support.
- **Frozen C ABI v1 & Multiplatform Native Drivers (`c_src/`):**
  - `Vitro.Protocol` & `Vitro.Protocol.Event` compact binary wire protocol (`CREATE_NODE`, `UPDATE_PROPS`, `SET_FRAME`, `INSERT_CHILD`, `REMOVE_NODE`, `DESTROY_NODE`, `COMMIT_BATCH`) implemented in `c_src/vitro_driver.h`, `c_src/vitro_protocol.{h,c}`, and `c_src/vitro_nif.c`, with zero-copy `iodata` forwarding in Elixir drivers.
  - **Headless:** `Vitro.Driver.Memory` for millisecond `ExUnit` verification without a display server.
  - **macOS (`Vitro.Driver.MacOS`):** AppKit host (`priv/vitro_macos_host`) + CoreText NIF (`priv/vitro_macos_nif.so`) + Cocoa dialogs (`priv/vitro_macos_dialogs`) featuring `os_unfair_lock` 64-slot `CTFontRef` and 16-slot `CTParagraphStyleRef` LRU caches, main-thread `NSFont` cache, `CATransaction` atomic batch updates, single-syscall event IPC, vibrancy (`NSVisualEffectView`), SF Symbols (`symbol`, `symbol_color`), GPU linear gradients (`background_gradient`), Retina Dock app icon, and CLI/runtime live `app_name` & `app_icon` (`"default"`, `"sf:<symbol>[:#RRGGBB]"`, or file path).
  - **Linux (`Vitro.Driver.Linux`):** GTK4 + Pango/Cairo host and NIF (`c_src/linux/`).
  - **Windows (`Vitro.Driver.Windows`):** Win32 + DirectWrite/GDI host and NIF (`c_src/windows/`) with Per-Monitor DPI v2 awareness and MSYS2 UCRT64 build support.
  - **iOS & Android:** `Vitro.Driver.IOS`, `Vitro.Driver.IOSSimulator` (UIKit host `priv/VitroIOSHost.app` with Safe Area support), `Vitro.Driver.Android` (JNI/ALooper), plus `Vitro.Mobile.Lifecycle`, `Vitro.Mobile.Gesture`, `Vitro.Mobile.Bridge`, and `Vitro.Mobile.Packager`.
- **Mix CLI, Packaging & Precompiled Binaries:**
  - Mix tasks: `mix vitro.new`, `mix vitro.setup`, `mix vitro.compile_native`, `mix vitro.run` (`--hot-reload`, `--width`, `--height`, `--name`, `--icon`), `mix vitro.ios`, `mix vitro.build`, and `mix vitro.mobile`.
  - `Vitro.Packager` for deterministic self-contained desktop bundles with compact ERTS `vm.args` tuning and OTP app stripping.
  - `Vitro.Precompiled` zero-dep release tarball downloader (`:httpc` + `:erl_tar` + SHA-256 verification).
- **Showcase, Benchmarks, Tests & CI:**
  - Responsive cross-platform showcase app ([examples/vitro_showcase.exs](examples/vitro_showcase.exs)) featuring Desktop & Mobile layouts, 60 FPS GPU Stress Lab, and live App Identity & Dock Icon controls.
  - Benchmark suite (`bench/phase0_bench.exs`, `bench/phase1_bench.exs`, `bench/ram_and_stress_bench.exs`, `bench/release_rss_bench.exs`, `bench/perf_wave_bench.exs`).
  - C ASan/UBSan protocol test & 10,000-input fuzzer (`c_src/test_protocol.c`), 149 `ExUnit` tests, and GitHub Actions CI & precompiled release workflows (macOS, Linux GTK4, Windows UCRT64).

[Unreleased]: https://github.com/manuelgarcia/vitro/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/manuelgarcia/vitro/releases/tag/v0.1.0
