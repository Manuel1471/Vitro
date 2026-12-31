# Vitro CLI Reference

Vitro provides 7 Mix tasks under `lib/mix/tasks/` covering project scaffolding, native binary setup, local compilation, live desktop/iOS execution, desktop packaging, and mobile builds.

| Task | Purpose |
| --- | --- |
| [`mix vitro.new`](#mix-vitronew) | Scaffold a new Vitro application |
| [`mix vitro.setup`](#mix-vitrosetup) | Check or install precompiled native binaries |
| [`mix vitro.compile_native`](#mix-vitrocompile_native) | Compile the macOS CoreText NIF, AppKit host, and Cocoa dialogs |
| [`mix vitro.run`](#mix-vitrorun) | Run a `Vitro.App` module or `.exs` script on macOS AppKit |
| [`mix vitro.ios`](#mix-vitroios) | Boot and run a `Vitro.App` in the iOS Simulator |
| [`mix vitro.build`](#mix-vitrobuild) | Package a distributable macOS, Linux, or Windows desktop bundle |
| [`mix vitro.mobile`](#mix-vitromobile) | Check mobile toolchains, build native libs, or package offline iOS/Android bundles |

---

## `mix vitro.new`

Source: `lib/mix/tasks/vitro.new.ex` (`Mix.Tasks.Vitro.New`)

Scaffolds a complete, ready-to-run Vitro desktop project with a dark-mode `Vitro.App` counter and headless `ExUnit` tests.

### Usage

```bash
mix vitro.new <path> [--module ModuleName] [--force]
```

### Arguments & Options

| Flag / Arg | Alias | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `<path>` | — | positional | *(required)* | Target directory path; basename is normalized to the OTP `:app` atom. |
| `--module` | `-m` | string | `Macro.camelize(app_name)` | Root Elixir module name (e.g. `MyApp` or `Acme.Desktop`). |
| `--force` | — | boolean | `false` | Overwrite existing generated files if present. |

### Generated Files

- `mix.exs` (with `{:vitro, "~> 0.1"}` and `:vitro` packaging defaults)
- `.formatter.exs`
- `lib/<app>.ex`
- `lib/<app>/app.ex`
- `test/test_helper.exs`
- `test/<app>_test.exs`
- `README.md`

### Examples

```bash
# Default module name derived from path (MyApp / MyApp.App)
mix vitro.new my_app

# Explicit nested module name and overwrite
mix vitro.new ./apps/studio --module Acme.Studio --force
```

---

## `mix vitro.setup`

Source: `lib/mix/tasks/vitro.setup.ex` (`Mix.Tasks.Vitro.Setup`)

Checks local native artifacts in `priv/` or downloads and verifies precompiled release tarballs via `Vitro.Precompiled.ensure_installed/1` using Erlang STDLIB `:httpc` and `:erl_tar` (zero external dependencies).

### Usage

```bash
mix vitro.setup [--version X.Y.Z] [--force] [--check] [--build-fallback] [--sha256 HEX] [--base-url URL] [--repo OWNER/REPO] [--priv-dir DIR]
```

### Options

| Flag | Type | Default | Description |
| --- | --- | --- | --- |
| `--version` | string | `Mix.Project.config()[:version] \|\| "0.1.0"` | Release version tag to download. |
| `--force` | boolean | `false` | Re-download and overwrite existing native binaries. |
| `--check` | boolean | `false` | Print local `priv/` artifact status (`present`/`missing`) without downloading or compiling. |
| `--build-fallback` | boolean | `false` | Run `mix vitro.compile_native` if precompiled download fails. |
| `--sha256` | string | `nil` | Expected 64-char SHA-256 hex digest to verify before extraction. |
| `--base-url` | string | `"https://github.com/Manuel1471/Vitro/releases/download"` | Override release base URL. |
| `--repo` | string | `nil` | GitHub `"owner/repo"` shorthand used when `--base-url` is not set. |
| `--priv-dir` | string | `:code.priv_dir(:vitro)` | Override target `priv/` directory. |

### Supported Target Triples

- `aarch64-apple-darwin` / `x86_64-apple-darwin` (`vitro_macos_host`, `vitro_macos_nif.so`)
- `x86_64-unknown-linux-gnu` / `aarch64-unknown-linux-gnu` (`vitro_linux_host`, `vitro_linux_nif.so`)
- `x86_64-pc-windows-gnu` (`vitro_windows_host.exe`, `vitro_windows_nif.dll`)

### Examples

```bash
# Inspect local binaries without network access
mix vitro.setup --check

# Install precompiled release binaries, compiling locally if unavailable
mix vitro.setup --build-fallback

# Force-download a specific version with SHA-256 verification
mix vitro.setup --version 0.1.0 --force --sha256 <64-char-hex-digest>
```

---

## `mix vitro.compile_native`

Source: `lib/mix/tasks/vitro.compile_native.ex` (`Mix.Tasks.Vitro.CompileNative`)

Compiles Vitro's native macOS binaries by executing `make -C c_src all` in the project root:

- `priv/vitro_macos_nif.so` (CoreText measurer + C protocol NIF)
- `priv/vitro_macos_host` (AppKit windowing/rendering host)
- `priv/vitro_macos_dialogs` (native Cocoa `NSOpenPanel` / `NSSavePanel` / `NSAlert` CLI helper)

### Usage

```bash
mix vitro.compile_native
```

Takes no CLI flags. Raises if `c_src/` is missing or `make` exits non-zero.

---

## `mix vitro.run`

Source: `lib/mix/tasks/vitro.run.ex` (`Mix.Tasks.Vitro.Run`)

Launches a `Vitro.App` module or `.exs` script on `Vitro.Driver.MacOS`. Automatically compiles native macOS artifacts via `mix vitro.compile_native` if `priv/vitro_macos_nif.so` or `priv/vitro_macos_host` is missing.

### Usage

```bash
mix vitro.run <AppModule | path/to/app.exs> [--hot-reload] [--width 800] [--height 600] [--name "My App"] [--icon IconSpec]
```

### Arguments & Options

| Flag / Arg | Type | Default | Description |
| --- | --- | --- | --- |
| `<AppModule \| .exs>` | positional | *(required)* | Compiled `Vitro.App` module name or path to a `.exs` file defining one. |
| `--hot-reload` | boolean | `false` | Watch source files (`[app_arg, "lib"]` for `.exs`, `["lib"]` for modules) via `Vitro.HotReload`. |
| `--width` | integer | `800` | Initial window width in points. |
| `--height` | integer | `600` | Initial window height in points. |
| `--name` | string | `nil` | Native macOS menu bar app name and `:app_name` passed in `app_opts`. |
| `--icon` | string | `nil` | Dock icon spec (`"default"`, `"sf:<symbol>[:#RRGGBB]"`, or local `.png`/`.icns` path) and `:app_icon` passed in `app_opts`. |

### Examples

```bash
# Run a compiled app module with hot reload
mix vitro.run MyApp.App --hot-reload

# Run the showcase script with custom viewport, name, and SF Symbol Dock icon
mix vitro.run examples/vitro_showcase.exs \
  --hot-reload \
  --width 1120 \
  --height 720 \
  --name "Vitro Studio" \
  --icon "sf:bolt.fill:#38BDF8"
```

---

## `mix vitro.ios`

Source: `lib/mix/tasks/vitro.ios.ex` (`Mix.Tasks.Vitro.Ios`)

Builds (if needed), boots, installs, and launches `priv/VitroIOSHost.app` (`dev.vitro.ios.host`) in the iOS Simulator, streaming frames from `Vitro.Driver.IOSSimulator` over localhost TCP at a fixed `{402.0, 874.0}` viewport.

### Usage

```bash
mix vitro.ios [examples/vitro_showcase.exs | AppModule] [--device UUID_OR_NAME] [--port 47891]
```

### Arguments & Options

| Flag / Arg | Type | Default | Description |
| --- | --- | --- | --- |
| `[app_arg]` | positional | `"examples/vitro_showcase.exs"` | Optional `Vitro.App` module or `.exs` script path. |
| `--device` | string | already-booted simulator or `"iPhone 17 Pro"` | Simulator device name or UDID passed to `xcrun simctl`. |
| `--port` | integer | `47891` | Localhost TCP port (`127.0.0.1`) for the Simulator bridge (`SIMCTL_CHILD_VITRO_IOS_PORT`). |

### Examples

```bash
# Run the default showcase in an already-booted simulator (or iPhone 17 Pro)
mix vitro.ios

# Run a custom app on a specific simulator and port
mix vitro.ios MyApp.App --device "iPhone 16 Pro" --port 48100
```

---

## `mix vitro.build`

Source: `lib/mix/tasks/vitro.build.ex` (`Mix.Tasks.Vitro.Build`)

Packages a distributable desktop bundle using `Vitro.Packager`:
- **macOS (`:macos`):** `<Name>.app` bundle (`Info.plist`, `Contents/MacOS/`, `Contents/Resources/`).
- **Linux (`:linux`):** `<Name>.AppDir` bundle (`.desktop` entry, `AppRun`, `usr/bin/`, `usr/lib/`).
- **Windows (`:windows`):** `<Name>-windows` portable directory with Per-Monitor DPI Aware v2 manifest and `.bat` launcher.

Defaults are read from `Mix.Project.config()[:vitro]` in `mix.exs` (`name`, `app_module`/`app`, `bundle_id`, `target`, `output_dir`/`output`, `icon`, `version`) and overridden by CLI flags.

### Usage

```bash
mix vitro.build [--target macos|linux|windows] [--name NAME] [--app MODULE] [--output DIR] [--dry-run] [--version VERSION] [--bundle-id ID] [--icon PATH]
```

### Options

| Flag | Alias | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `--target` | `-t` | string | Host OS (`macos`, `linux`, or `windows`) | Target desktop platform. |
| `--name` | `-n` | string | `mix.exs` `:vitro[:name]` *(required)* | Display name of the application bundle. |
| `--app` | `-a` | string | `mix.exs` `:vitro[:app_module]` *(required)* | Root `Vitro.App` module (e.g. `MyApp.App`). |
| `--output` | `-o` | string | `"_build/vitro_dist"` | Output directory for the generated bundle. |
| `--dry-run` | — | boolean | `false` | Print planned bundle path and file list without writing to disk. |
| `--version` | — | string | `Mix.Project.config()[:version] \|\| "0.1.0"` | Application bundle version string. |
| `--bundle-id` | — | string | `"dev.vitro.<slug>"` | Reverse-DNS bundle identifier (e.g. `com.example.myapp`). |
| `--icon` | — | string | `nil` | Optional path to bundle icon (`.icns`, `.png`, `.ico`). |

### Examples

```bash
# Preview macOS bundle plan without writing files
mix vitro.build --target macos --name "MyApp" --app MyApp.App --dry-run

# Build Linux AppDir using :vitro defaults from mix.exs
mix vitro.build --target linux --output dist/linux

# Build Windows portable bundle with explicit metadata
mix vitro.build --target windows --name "MyApp" --app MyApp.App --bundle-id "dev.vitro.myapp" --version "0.1.0"
```

---

## `mix vitro.mobile`

Source: `lib/mix/tasks/vitro.mobile.ex` (`Mix.Tasks.Vitro.Mobile`)

Inspects iOS (Xcode/SDKs) and Android (NDK/`ndk-build`) toolchains, compiles mobile native driver libraries (`c_src/ios/build_ios.sh`, `c_src/android/build_android.sh`), or packages offline mobile bundles via `Vitro.Mobile.Packager`.

### Usage

```bash
mix vitro.mobile [--ios] [--android] [--check | --build | --package] [options]
```

If neither `--ios` nor `--android` is passed, the task targets **both** platforms. If neither `--build` nor `--package` is passed (or if `--check` is passed), it runs toolchain inspection without raising.

### Options

| Flag | Alias | Type | Default | Description |
| --- | --- | --- | --- | --- |
| `--ios` | — | boolean | `false` | Target iOS (`iphoneos` / `iphonesimulator`). |
| `--android` | — | boolean | `false` | Target Android (`arm64-v8a` / NDK). |
| `--check` | — | boolean | `false` | Inspect Xcode/iOS SDK or Android NDK availability (default action). |
| `--build` | — | boolean | `false` | Run `c_src/ios/build_ios.sh` and/or `c_src/android/build_android.sh`. |
| `--package` | — | boolean | `false` | Generate offline `<Name>.app/` (iOS with `--disable-jit`) and/or `<Name>-android/` Gradle/NDK bundle. |
| `--name` | `-n` | string | `mix.exs` `:vitro[:name]` *(required for `--package`)* | Application name. |
| `--app` | `-a` | string | `mix.exs` `:vitro[:app_module]` *(required for `--package`)* | Root `Vitro.App` module. |
| `--output` | `-o` | string | `"_build/vitro_mobile"` | Output directory for packaged mobile bundles. |
| `--dry-run` | — | boolean | `false` | Print planned mobile bundle paths without touching disk. |
| `--version` | — | string | `Mix.Project.config()[:version] \|\| "0.1.0"` | App version string. |
| `--bundle-id` | — | string | `"dev.vitro.<slug>"` | Bundle/application identifier. |
| `--min-sdk` | — | string | `"15.0"` (iOS) / `"24"` (Android) | Minimum deployment target (`MinimumOSVersion` / `minSdk`). |

### Examples

```bash
# Check both iOS and Android toolchains
mix vitro.mobile --ios --android --check

# Compile iOS static library (libvitro_ios.a)
mix vitro.mobile --ios --build

# Dry-run an offline iOS bundle (W^X --disable-jit + Info.plist + deep-link scheme)
mix vitro.mobile --ios --package --name "MyApp" --app MyApp.App --dry-run

# Generate an offline Android Gradle/NDK project directory
mix vitro.mobile --android --package --name "MyApp" --app MyApp.App --min-sdk 26
```
