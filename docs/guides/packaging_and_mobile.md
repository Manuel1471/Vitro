# Desktop Packaging and Mobile Builds

Vitro supports packaging pure-Elixir applications into self-contained desktop bundles (`mix vitro.build` / `Vitro.Packager`) and building native iOS/Android driver libraries (`mix vitro.mobile` / `c_src/ios` / `c_src/android`) paired with `Vitro.Mobile.Lifecycle` and `Vitro.Mobile.Gesture`.

---

## 1. Desktop Packaging (`mix vitro.build` & `Vitro.Packager`)

`Vitro.Packager` builds distributable desktop bundles for `:macos` (`.app`), `:linux` (`.AppDir`), and `:windows` (portable directory with Per-Monitor DPI Aware v2 manifest).

### 1.1 Declarative Configuration in `mix.exs`

You can configure project defaults under `:vitro` in `mix.exs`:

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
- `--target` / `-t`: `macos`, `linux`, or `windows` (defaults to current host OS)
- `--name` / `-n`: Application display name
- `--app` / `-a`: `Vitro.App` module name
- `--output` / `-o`: Output directory (default `_build/vitro_dist`)
- `--version`: Bundle version string (defaults to project `:version` or `"0.1.0"`)
- `--bundle-id`: Reverse-DNS bundle ID (defaults to `"dev.vitro.<slug>"`)
- `--icon`: Path to platform icon file
- `--dry-run`: Plans the bundle and prints output files without writing to disk

### 1.2 Bundle Layouts Produced

- **macOS (`.app`):**
  - `<Name>.app/Contents/Info.plist` (with `NSHighResolutionCapable = true`)
  - `<Name>.app/Contents/MacOS/<slug>` (executable `0o755` launcher script)
  - `<Name>.app/Contents/Resources/vitro_macos_host` and `vitro_macos_nif.so` (copied from `priv/` if present)
- **Linux (`.AppDir`):**
  - `<Name>.AppDir/AppRun` (executable `0o755` entry script setting `APPDIR`, `PATH`, `LD_LIBRARY_PATH`)
  - `<Name>.AppDir/<slug>.desktop` (freedesktop desktop entry)
  - `<Name>.AppDir/usr/bin/<slug>` (plus `vitro_linux_host` if built in `priv/`)
  - `<Name>.AppDir/usr/lib/` (plus `vitro_linux_nif.so` if built in `priv/`)
- **Windows (portable directory):**
  - `<Name>-windows/<slug>.bat`
  - `<Name>-windows/manifest.xml` (`dpiAware: true/pm` and `dpiAwareness: PerMonitorV2`)
  - `<Name>-windows/priv/` (copying `vitro_windows_host.exe` and `vitro_windows_nif.dll` if built in `priv/`)

### 1.3 OTP Application Stripping

To keep release footprints small, `Vitro.Packager.default_strip_otp_apps/0` excludes non-UI OTP applications by default:

```elixir
[:wx, :observer, :debugger, :et, :megaco, :mnesia, :snmp, :ssh, :tftp, :ftp, :eldap]
```

You can override `:strip_otp_apps` programmatically via `Vitro.Packager.config/1` and `Vitro.Packager.build/1`.

---

## 2. Mobile Builds (iOS & Android)

### 2.1 Toolchain Inspection & Native Builds (`mix vitro.mobile`)

Check whether Xcode iOS SDKs or the Android NDK are available locally:

```bash
mix vitro.mobile --ios --check
mix vitro.mobile --android --check
mix vitro.mobile --ios --android --check
```

Compile the mobile native libraries:

```bash
mix vitro.mobile --ios --build
mix vitro.mobile --android --build
```

### 2.2 iOS (`c_src/ios` & `Vitro.Driver.IOS`)

- **Sources:** `c_src/ios/uikit_driver.h`, `c_src/ios/uikit_driver.m`, `c_src/ios/build_ios.sh`
- **Output:** `priv/ios/libvitro_ios.a` (`arm64` static archive, configurable via `SDK=iphonesimulator` / `ARCH` / `MIN_IOS_VERSION`)
- **W^X & Code-Signing Compliance:** Apple iOS enforces W^X memory protection on non-jailbroken devices, so embedded ERTS must be cross-compiled with `--disable-jit` (interpreter mode) and statically linked with `libvitro_ios.a` into the Xcode target—requiring zero dynamic `.so` loading at runtime.
- **Driver:** `Vitro.Driver.IOS` implements `Vitro.Driver` and supports `:headless`, `:simulator`, and `:native` modes alongside safe-area, orientation, keyboard height, lifecycle, and gesture APIs.

### 2.3 Android (`c_src/android` & `Vitro.Driver.Android`)

- **Sources:** `c_src/android/android_driver.h`, `c_src/android/android_driver.c`, `c_src/android/build_android.sh`
- **Output:** `priv/android/arm64-v8a/libvitro_android.so` and `priv/android/x86_64/libvitro_android.so` (requires `ANDROID_NDK_HOME` or `ANDROID_NDK_ROOT`)
- **Main-Thread Integration:** Exposes `JNI_OnLoad`, `vitro_android_init`, `vitro_android_apply_batch`, `vitro_android_dispatch_batch_on_main_thread` (via `ALooper` + pipe FD), and `vitro_android_handle_native_event`.
- **Driver:** `Vitro.Driver.Android` implements `Vitro.Driver` in `:headless`, `:simulator`, and `:native` modes.

---

## 3. Mobile Lifecycle, Safe Areas, and Gestures

### 3.1 `Vitro.Mobile.Lifecycle`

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

### 3.2 `Vitro.Mobile.Gesture`

`Vitro.Mobile.Gesture` is a pure-Elixir deterministic multi-touch recognizer recognizing `:tap`, `:double_tap`, `:long_press`, `:pan`, `:swipe` (`:left`, `:right`, `:up`, `:down`), and 2-finger `:pinch`:

```elixir
alias Vitro.Mobile.Gesture

g = Gesture.new(tap_max_distance: 10.0, double_tap_ms: 300, long_press_ms: 500, swipe_min_distance: 40.0)
{g, []} = Gesture.handle_touch(g, {:down, 1, 100.0, 100.0, 0})
{_g, events} = Gesture.handle_touch(g, {:up, 1, 102.0, 101.0, 80})
# => [{:tap, %{x: 102.0, y: 101.0}}]
```

Both `Vitro.Driver.IOS` and `Vitro.Driver.Android` embed `Lifecycle` and `Gesture` directly (`transition/2`, `set_orientation/2`, `set_safe_area/2`, `set_keyboard_height/2`, `usable_viewport/1`, `handle_touch/2`).
