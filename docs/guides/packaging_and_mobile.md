# Desktop Packaging, Precompiled Binaries, and Mobile Builds

Vitro supports shipping pure-Elixir applications as self-contained desktop bundles (`mix vitro.build` / `Vitro.Packager`), distributing precompiled native host/NIF binaries with SHA-256 verification (`mix vitro.setup` / `Vitro.Precompiled`), running live on the iOS Simulator (`mix vitro.ios`), and packaging offline iOS/Android bundles (`mix vitro.mobile` / `Vitro.Mobile.Packager` / ERTS embedding scripts).

---

## 1. Desktop Packaging (`mix vitro.build` & `Vitro.Packager`)

`Vitro.Packager` builds distributable desktop bundles for `:macos` (`.app`), `:linux` (`.AppDir`), and `:windows` (portable directory with Per-Monitor DPI Aware v2 manifest).

### 1.1 Declarative Configuration in `mix.exs`

Configure project defaults under `:vitro` in `mix.exs`:

```elixir
def project do
  [
    app: :my_app,
    version: "0.1.0",
    elixir: "~> 1.18",
    vitro: [
      name: "MyApp",
      app_module: MyApp,
      bundle_id: "com.example.myapp",
      target: :macos,
      output_dir: "_build/vitro_dist"
    ]
  ]
end
```

CLI flags override values from `mix.exs`:

```bash
mix vitro.build --target macos --name "MyApp" --app MyApp --output _build/vitro_dist
mix vitro.build --target linux --name "MyApp" --app MyApp
mix vitro.build --target windows --name "MyApp" --app MyApp
```

Supported flags:

- `--target` / `-t` — `macos`, `linux`, or `windows` (defaults to current host OS via `:os.type/0`)
- `--name` / `-n` — Application display name
- `--app` / `-a` — `Vitro.App` module name
- `--output` / `-o` — Output directory (default `_build/vitro_dist`)
- `--version` — Bundle version string (defaults to project `:version` or `"0.1.0"`)
- `--bundle-id` — Reverse-DNS bundle ID (defaults to `"dev.vitro.<slug>"`)
- `--icon` — Path to platform icon file (`.icns`/`.png`/`.ico`)
- `--dry-run` — Plans the bundle and prints all planned output paths without writing to disk

### 1.2 Bundle Layouts Produced

- **macOS (`<Name>.app/`):**
  - `Contents/Info.plist` (with `CFBundleIdentifier`, `CFBundleExecutable`, `NSHighResolutionCapable = true`, optional `CFBundleIconFile`)
  - `Contents/MacOS/<slug>` (executable `0o755` launcher script exporting `ERL_FLAGS`, `VITRO_HOST_BIN`, `VITRO_NIF_PATH`, running `Contents/Resources/rel/bin/<slug>` if present or `elixir -e ...`)
  - `Contents/Resources/vitro_macos_host`, `vitro_macos_nif.so`, and optional icon (copied from `priv/` when present)
- **Linux (`<Name>.AppDir/`):**
  - `AppRun` (executable `0o755` entry script setting `APPDIR`, `PATH`, `LD_LIBRARY_PATH`, `ERL_FLAGS`)
  - `<slug>.desktop` (freedesktop desktop entry)
  - `usr/bin/<slug>` (plus `vitro_linux_host` if present in `priv/`)
  - `usr/lib/` (plus `vitro_linux_nif.so` if present in `priv/`)
- **Windows (`<Name>-windows/`):**
  - `<slug>.bat` (sets `ERL_FLAGS`, `VITRO_HOST_BIN`, `VITRO_NIF_PATH`, launches `rel\bin\<slug>.bat` or `elixir -e ...`)
  - `manifest.xml` (`dpiAware: true/pm` and `dpiAwareness: PerMonitorV2`)
  - `priv/` (copies `vitro_windows_host.exe`, `vitro_windows_nif.dll`, and optional icon when present)

### 1.3 ERTS VM Flags & OTP Application Stripping

Generated desktop launchers automatically export `ERL_FLAGS` using `Vitro.Packager.desktop_vm_args/0`:

```text
+S 2:2 +SDcpu 1:1 +SDio 1 +sbwt none +sbwtdcpu none +sbwtdio none +MMscs 16 +MHlmbcs 256 +MBlmbcs 256 +MBas aobf +MEas aobf
```

These flags cap schedulers/dirty schedulers (`2:2`), disable busy-wait spinning (`+sbwt none`), and use compact ERTS memory allocators (`+MMscs 16 +MHlmbcs 256 +MBlmbcs 256 +MBas aobf +MEas aobf`) to minimize idle CPU wakeups and RAM usage.

To keep release sizes small, `Vitro.Packager.default_strip_otp_apps/0` excludes non-UI OTP applications by default:

```elixir
[:wx, :observer, :debugger, :et, :megaco, :mnesia, :snmp, :ssh, :tftp, :ftp, :eldap]
```

You can also invoke `Vitro.Packager.config/1`, `build/1`, `info_plist/1`, `desktop_entry/1`, and `windows_manifest/1` directly in Elixir release tooling and pass custom `:strip_otp_apps`.

---

## 2. Precompiled Native Binary Distribution (`Vitro.Precompiled` & `mix vitro.setup`)

To allow zero-compiler-friction installation on developer machines without requiring `clang`, Xcode, GCC, or GTK headers for standard desktop use, Vitro provides `Vitro.Precompiled` and `mix vitro.setup`.

### 2.1 Supported Triples & Artifacts

| Target Triple | Required `priv/` Artifacts |
|---|---|
| `aarch64-apple-darwin` | `vitro_macos_host`, `vitro_macos_nif.so` |
| `x86_64-apple-darwin` | `vitro_macos_host`, `vitro_macos_nif.so` |
| `x86_64-unknown-linux-gnu` | `vitro_linux_host`, `vitro_linux_nif.so` |
| `aarch64-unknown-linux-gnu` | `vitro_linux_host`, `vitro_linux_nif.so` |
| `x86_64-pc-windows-gnu` | `vitro_windows_host.exe`, `vitro_windows_nif.dll` |

Tarballs follow the naming convention `vitro-native-v<version>-<triple>.tar.gz` (for example `vitro-native-v0.1.0-aarch64-apple-darwin.tar.gz`) under `https://github.com/Manuel1471/Vitro/releases/download/v<version>/`.

### 2.2 Using `mix vitro.setup`

```bash
# Inspect local priv/ binaries without downloading or compiling
mix vitro.setup --check

# Download and extract precompiled binaries for the detected host triple
mix vitro.setup

# Verify tarball integrity against an explicit SHA-256 hex digest
mix vitro.setup --version 0.1.0 --sha256 <64-char-hex-digest>

# Fall back to local compilation (mix vitro.compile_native) if download fails
mix vitro.setup --build-fallback
```

All `mix vitro.setup` flags: `--version`, `--force`, `--check`, `--build-fallback`, `--sha256`, `--base-url`, `--repo`, `--priv-dir`.

### 2.3 `Vitro.Precompiled` API & SHA-256 Release Pipeline

`Vitro.Precompiled` uses Erlang's built-in `:httpc`, `:inets`, `:ssl` (with `:public_key.cacerts_get/0` peer/hostname verification), `:crypto`, and `:erl_tar`:

- `Vitro.Precompiled.target_triple/0` & `target_triple/2` — Maps OS/arch to a supported triple
- `Vitro.Precompiled.artifact_status/1` & `installed?/1` — Inspects `priv/` without network I/O
- `Vitro.Precompiled.ensure_installed/1` — Downloads, optionally verifies `:expected_sha256` with constant-time `:crypto.hash_equals/2`, checks tar entries against path traversal (`/` or `..`), and extracts into `priv_dir`
- `Vitro.Precompiled.sha256_file/1`, `verify_checksum/2`, and `generate_checksums/1` — Compute and verify `sha256sum`-compatible digests

In CI, [`.github/workflows/release.yml`](../../.github/workflows/release.yml) builds native binaries across three runners on every `v*` tag (or manual `workflow_dispatch`):

1. **`build_macos` (`macos-15`)** — Runs `make -C c_src all`, checks `./priv/vitro_macos_host --version`, and packages `priv/vitro_macos_*` (`vitro_macos_host`, `vitro_macos_nif.so`, `vitro_macos_dialogs`).
2. **`build_linux` (`ubuntu-latest`)** — Installs `libgtk-4-dev libpango1.0-dev libcairo2-dev pkg-config`, runs `make -C c_src/linux all`, checks `./priv/vitro_linux_host --version`, and packages `priv/vitro_linux_*`.
3. **`build_windows` (`windows-latest` + MSYS2 UCRT64)** — Runs `make -C c_src/windows all` with `mingw-w64-ucrt-x86_64-gcc`, checks `./priv/vitro_windows_host.exe --version`, and packages `priv/vitro_windows_*`.
4. **`release` (`ubuntu-latest`)** — Downloads all tarballs, generates `SHA256SUMS.txt` (`sha256sum vitro-native-*.tar.gz > SHA256SUMS.txt`), and publishes tarballs + `SHA256SUMS.txt` to the GitHub Release on `refs/tags/v*`.

---

## 3. Live iOS Simulator Workflow (`mix vitro.ios`)

During day-to-day development on macOS, you do not need to cross-compile ERTS to test on iOS. `mix vitro.ios` runs your `Vitro.App` live inside the Xcode iOS Simulator over a local TCP bridge (`Vitro.Driver.IOSSimulator`):

```bash
# Run the showcase app on the booted simulator or default "iPhone 17 Pro"
mix vitro.ios

# Run a custom app file on a specific simulator device and TCP port
mix vitro.ios lib/my_app.exs --device "iPhone 16" --port 47891
```

How `mix vitro.ios` works:

1. Ensures `Vitro.Driver.MacOS.NIF` is compiled and loaded for in-process CoreText text measurement.
2. Builds and ad-hoc signs `priv/VitroIOSHost.app` via `c_src/ios/build_ios_sim.sh` (targeting `arm64-apple-ios17.0-simulator` with `UIKit` + `CoreText`) if not already present.
3. Starts `Vitro.Driver.IOSSimulator` listening on `127.0.0.1` (default port `47891`, `{:packet, 4}` framing) and boots `Vitro.Runtime`. Mutation batches sent before the Simulator connects are buffered in `applied_batches` and replayed automatically upon socket connection.
4. Boots the Simulator via `xcrun simctl`, opens `Simulator.app`, installs `priv/VitroIOSHost.app`, and launches `dev.vitro.ios.host` with `SIMCTL_CHILD_VITRO_IOS_PORT=<port>`.

---

## 4. Offline Mobile Packaging & ERTS Cross-Compilation

### 4.1 Toolchain Inspection & Native Builds (`mix vitro.mobile`)

Check whether Xcode iOS SDKs or the Android NDK are available locally:

```bash
mix vitro.mobile --ios --check
mix vitro.mobile --android --check
mix vitro.mobile --ios --android --check
```

Compile the mobile native driver libraries (`priv/ios/libvitro_ios.a` and `priv/android/{arm64-v8a,x86_64}/libvitro_android.so`):

```bash
mix vitro.mobile --ios --build
mix vitro.mobile --android --build
```

### 4.2 Offline Bundle Generation (`Vitro.Mobile.Packager` & `--package`)

Generate self-contained offline mobile bundle layouts with `mix vitro.mobile --package` (reads `:vitro` defaults from `mix.exs` just like `mix vitro.build`):

```bash
mix vitro.mobile --ios --package --name "MyApp" --app MyApp --bundle-id com.example.myapp --min-sdk 15.0
mix vitro.mobile --android --package --name "MyApp" --app MyApp --bundle-id com.example.myapp --min-sdk 24
# Add --dry-run to inspect planned paths without writing files
```

- **iOS (`<Name>.app/`):**
  - `Info.plist` with `LSRequiresIPhoneOS = true`, `MinimumOSVersion` (default `"15.0"`), `UILaunchScreen`, and `CFBundleURLTypes`
  - `erts_config.args` containing `Vitro.Mobile.Packager.mobile_vm_args(:ios)` (with `--disable-jit`) plus `-env VITRO_BUNDLE_ID`, `-env VITRO_APP_VERSION`, `-env VITRO_APP_MODULE`
  - `release/` directory for the compiled Elixir release
  - `libvitro_ios.a` (copied from `priv/ios/libvitro_ios.a` if present)
- **Android (`<Name>-android/`):**
  - `AndroidManifest.xml` (`minSdkVersion` default `"24"`, `targetSdkVersion="35"`, `INTERNET` permission, `.VitroActivity` with `MAIN`/`LAUNCHER` and deep-link `VIEW`/`DEFAULT`/`BROWSABLE` `<intent-filter>`)
  - `build.gradle` (`compileSdk 35`, `targetSdk 35`, `abiFilters 'arm64-v8a', 'x86_64'`, `useLegacyPackaging = true`)
  - `erts_config.args` containing `Vitro.Mobile.Packager.mobile_vm_args(:android)`
  - `src/main/jniLibs/{arm64-v8a,x86_64}/libvitro_android.so` (when present in `priv/android/`)
  - `src/main/assets/release/` directory for the Elixir release

#### Deep-Link URL Schemes

`Vitro.Mobile.Packager` automatically derives a URL scheme from `:name` by lowercasing and replacing non-alphanumeric runs with `-` (prefixing `"vitro-"` if the slug does not start with `[a-z]`, or falling back to `"vitro"`). That scheme is written into `CFBundleURLSchemes` in iOS `Info.plist` and `<data android:scheme="..." />` in `AndroidManifest.xml`, allowing OAuth2 system-browser callbacks (`Vitro.Auth`) to route straight back into your mobile app.

### 4.3 iOS ERTS Cross-Compilation (`c_src/ios/embed_erts_ios.sh`)

Apple iOS enforces **W^X (`Write XOR Execute`)** memory protection on non-jailbroken devices, preventing JIT code generation pages and dynamic `.so` loading. `c_src/ios/embed_erts_ios.sh` cross-compiles Erlang/OTP ERTS in static W^X-compliant interpreter mode (`--disable-jit`) and embeds it into `<Name>.app/`:

```bash
./c_src/ios/embed_erts_ios.sh \
  --otp-src /path/to/otp_src_28 \
  --output _build/vitro_mobile/MyApp.app \
  --release-dir _build/prod/rel/my_app \
  --sdk iphoneos \
  --arch arm64 \
  --min-ios-version 15.0
```

Key configure flags enforced by `embed_erts_ios.sh`:

- `--disable-jit` — Runs BEAM in W^X-compliant interpreter mode
- `--enable-builtin-zlib`, `--disable-dynamic-ssl-lib`
- `--disable-shared --enable-static` — Produces `libbeam*.a`, `liberts*.a`, `libei*.a` staged under `<output>/erts/lib/`
- `--without-termcap --without-javac --without-odbc --without-wx --without-observer --without-debugger --without-et`
- Compiles/copies `priv/ios/libvitro_ios.a`, writes W^X `erts_config.args`, and copies `--release-dir` into `<output>/release/`. Pass `--dry-run` to preview every step first.

### 4.4 Android ERTS Cross-Compilation (`c_src/android/embed_erts_android.sh`)

`c_src/android/embed_erts_android.sh` cross-compiles Erlang/OTP ERTS shared libraries using the Android NDK LLVM toolchain (`ANDROID_NDK_HOME`, `ANDROID_NDK_ROOT`, or `NDK_HOME`) for `arm64-v8a` and `x86_64` (`--enable-builtin-zlib --disable-jit --enable-shared`):

```bash
ANDROID_NDK_HOME=/path/to/android-ndk \
  ./c_src/android/embed_erts_android.sh \
    --otp-src /path/to/otp_src_28 \
    --output _build/vitro_mobile/MyApp-android \
    --release-dir _build/prod/rel/my_app \
    --abis "arm64-v8a x86_64" \
    --api-level 24
```

It stages all built ERTS `.so` libraries and `libvitro_android.so` into `src/main/jniLibs/<abi>/`, generates `erts_config.args`, and copies `--release-dir` into `src/main/assets/release/`. Pass `--dry-run` to verify toolchain paths and configure flags without compiling.

### 4.5 Driver Details (`Vitro.Driver.IOS` & `Vitro.Driver.Android`)

- **iOS (`c_src/ios/uikit_driver.m`, `Vitro.Driver.IOS`):** Links `libvitro_ios.a` statically alongside ERTS on device, and supports `:headless`, `:simulator`, and `:native` modes in Elixir.
- **Android (`c_src/android/android_driver.c`, `Vitro.Driver.Android`):** Exposes `JNI_OnLoad`, `vitro_android_init`, `vitro_android_apply_batch`, `vitro_android_dispatch_batch_on_main_thread` (via `ALooper` + pipe FD), and `vitro_android_handle_native_event`, with `:headless`, `:simulator`, and `:native` modes.

---

## 5. Mobile Lifecycle, Safe Areas, and Gestures

### 5.1 `Vitro.Mobile.Lifecycle`

`Vitro.Mobile.Lifecycle` models mobile app state, device orientation, safe-area insets (notch / home indicator), software keyboard occlusion, and memory warnings:

```elixir
alias Vitro.Mobile.Lifecycle

lc =
  Lifecycle.new()
  |> Lifecycle.transition(:active)
  |> Lifecycle.set_orientation(:landscape)
  |> Lifecycle.set_safe_area({44.0, 16.0, 34.0, 16.0})
  |> Lifecycle.set_keyboard_height(260.0)

{usable_w, usable_h} = Lifecycle.usable_viewport(lc, {844.0, 390.0})
# => {812.0, 52.0}
```

Supported lifecycle transitions: `:active`, `:inactive`, `:background`, `:suspended`, and `:memory_warning` (increments `memory_warnings`).

### 5.2 `Vitro.Mobile.Gesture`

`Vitro.Mobile.Gesture` is a pure-Elixir deterministic multi-touch recognizer supporting `:tap`, `:double_tap`, `:long_press`, `:pan`, `:swipe` (`:left`, `:right`, `:up`, `:down`), and 2-finger `:pinch`:

```elixir
alias Vitro.Mobile.Gesture

g = Gesture.new(tap_max_distance: 10.0, double_tap_ms: 300, long_press_ms: 500, swipe_min_distance: 40.0)
{g, []} = Gesture.handle_touch(g, {:down, 1, 100.0, 100.0, 0})
{_g, events} = Gesture.handle_touch(g, {:up, 1, 102.0, 101.0, 80})
# => [{:tap, %{x: 102.0, y: 101.0}}]
```

Both `Vitro.Driver.IOS` and `Vitro.Driver.Android` embed `Lifecycle` and `Gesture` directly (`transition/2`, `set_orientation/2`, `set_safe_area/2`, `set_keyboard_height/2`, `usable_viewport/1`, `handle_touch/2`).
