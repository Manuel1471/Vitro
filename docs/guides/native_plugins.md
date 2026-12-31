# Native Plugins & Channels (`Vitro.Channel`)

Vitro keeps its core rendering and event ABI frozen at **7 UI primitives** (`VITRO_ABI_VERSION 1`) while routing all platform SDK access—such as haptics, Keychain/Keystore, Face ID/BiometricPrompt, native share sheets, camera, push notifications, and device metadata—through `Vitro.Channel` and the native plugin registry (`VITRO_PLUGIN_ABI_VERSION 1`).

---

## 1. Why the UI Core Stays Frozen at 7 Primitives

Vitro separates **UI rendering** from **device capabilities**:

1. **Stable UI Core (`VITRO_ABI_VERSION 1`, 7 Primitives):**
   Every platform driver (`c_src/macos/`, `c_src/ios/`, `c_src/linux/`, `c_src/windows/`, `c_src/android/`) only has to implement `:window`, `:view`, `:text`, `:text_input`, `:image`, `:scroll_view`, and `:canvas` over [the frozen C ABI v1](../spec/c_abi_v1.md) and [the 7 native primitives](../spec/primitives.md). Layout, reconciliation, widgets, themes, and OTP supervision stay in pure Elixir with zero per-SDK bloat in the rendering loop.
2. **Isolated OS Capabilities (`Vitro.Channel` + `VITRO_PLUGIN_ABI_VERSION 1`):**
   Device APIs (Face ID, Keychain, Haptics, Camera, Push Notifications, Share Sheets) evolve rapidly and carry OS-specific permissions and entitlements. By isolating them behind `Vitro.Channel` (Elixir) and `c_src/vitro_plugin.h` (`VITRO_PLUGIN_ABI_VERSION 1`), apps opt into only the plugins they need without changing the UI protocol, breaking existing platform drivers, or coupling UI frames to blocking OS SDK calls.
3. **Zero External Dependencies & Full Headless Testability:**
   `Vitro.Channel.Codec` serializes arguments and replies in a bounded Big-Endian binary format (`<<"VTC", 1::8>>`) in pure Elixir (`deps: []`). During `ExUnit` runs, `Vitro.Channel.Transport.Memory` executes the exact same channel path deterministically without an iOS Simulator, Android emulator, or physical device.

### Architecture Overview

```text
Elixir App / Starter Plugins (Vitro.Plugins.*)
  │
  ▼  use Vitro.Plugin, name: "..."
Vitro.Channel (GenServer: call_id correlation, timeouts, monitored event streams)
  │
  ├─► In-process Elixir handler (Vitro.Channel.register_handler/3)
  │
  └─► Vitro.Channel.Transport (@behaviour: send_call/5, subscribe/2)
        ├─► Vitro.Channel.Transport.Memory (ExUnit deterministic testing)
        └─► Native Bridge (c_src/vitro_plugin.h — VITRO_PLUGIN_ABI_VERSION 1)
              ├─ macOS (c_src/macos/vitro_macos_plugins.m)
              ├─ iOS   (c_src/ios/uikit_plugins.m)
              ├─ Android (JNI / Kotlin via c_src/android/)
              └─ Linux / Windows (C / Win32 / GTK4 via c_src/linux/, c_src/windows/)
```

---

## 2. Using the 5 Built-In Starter Plugins

Vitro ships with 5 official reference plugins under `Vitro.Plugins.*`, all built on `Vitro.Plugin` and `Vitro.Channel`:

| Plugin Module | Native Name | Key Functions |
| --- | --- | --- |
| [`Vitro.Plugins.Haptics`](../../lib/vitro/plugins/haptics.ex) | `"haptics"` | `impact/2,3`, `notification/2,3`, `selection/1,2` |
| [`Vitro.Plugins.SecureStorage`](../../lib/vitro/plugins/secure_storage.ex) | `"secure_storage"` | `put/3,4`, `get/2,3`, `delete/2,3`, `has_key?/2,3` |
| [`Vitro.Plugins.Biometrics`](../../lib/vitro/plugins/biometrics.ex) | `"biometrics"` | `available?/1,2`, `authenticate/2,3` |
| [`Vitro.Plugins.Share`](../../lib/vitro/plugins/share.ex) | `"share"` | `share_text/2,3`, `share_file/2,3` |
| [`Vitro.Plugins.DeviceInfo`](../../lib/vitro/plugins/device_info.ex) | `"device_info"` | `info/1,2` |

### End-to-End Example Using All 5 Starter Plugins

Start a `Vitro.Channel` (backed by your production transport or `Vitro.Channel.Transport.Memory` + each plugin's `memory_handler` fallback) and invoke the plugins directly from your app or `Vitro.Async` task:

```elixir
alias Vitro.Channel
alias Vitro.Channel.Transport.Memory
alias Vitro.Plugins.{Biometrics, DeviceInfo, Haptics, SecureStorage, Share}

# 1. Start a transport and channel (using in-memory reference handlers here)
{:ok, transport} =
  Memory.start_link(
    handlers: %{
      "haptics" => Haptics.memory_handler(),
      "secure_storage" => SecureStorage.memory_handler(),
      "biometrics" => Biometrics.memory_handler(),
      "share" => Share.memory_handler(),
      "device_info" => DeviceInfo.memory_handler(os: "macOS 15.2", dark_mode: true)
    }
  )

{:ok, channel} = Channel.start_link(transport: transport)

# 2. Haptics
:ok = Haptics.impact(channel, :medium)
:ok = Haptics.notification(channel, :success)
:ok = Haptics.selection(channel)

# 3. SecureStorage (supports UTF-8 strings and raw {:bytes, binary()} values)
:ok = SecureStorage.put(channel, "api_token", "secret-token-123")
{:ok, true} = SecureStorage.has_key?(channel, "api_token")
{:ok, "secret-token-123"} = SecureStorage.get(channel, "api_token")
:ok = SecureStorage.delete(channel, "api_token")
{:error, :not_found} = SecureStorage.get(channel, "api_token")

# 4. Biometrics
{:ok, true} = Biometrics.available?(channel)

case Biometrics.authenticate(channel, "Unlock vault", fallback_title: "Use Passcode") do
  {:ok, :authenticated} -> :unlocked
  {:error, :cancelled} -> :user_cancelled
  {:error, reason} -> {:auth_failed, reason}
end

# 5. Share
:ok = Share.share_text(channel, "Check out Vitro!", title: "Vitro UI", subject: "Native Elixir UI")
:ok = Share.share_file(channel, "/tmp/report.pdf", mime_type: "application/pdf", title: "Report")

# 6. DeviceInfo
{:ok, %{os: os, platform: platform, arch: arch, locale: locale, dark_mode: dark?}} =
  DeviceInfo.info(channel)
```

> **Tip:** `SecureStorage.put/4` also accepts `{:bytes, <<...>>}` when storing raw cryptographic keys or binary blobs without UTF-8 encoding overhead.

---

## 3. Writing a Custom Elixir Plugin (`use Vitro.Plugin`)

The [`Vitro.Plugin`](../../lib/vitro/plugin.ex) behaviour defines two callbacks:

- `plugin_name/0 :: String.t()` — Canonical string identifier matching the native registry name.
- `capabilities/0 :: [atom()]` — Capability atoms advertised by the plugin.

Calling `use Vitro.Plugin, name: "my_plugin", capabilities: [...]` implements `@behaviour Vitro.Plugin` and injects:

- `plugin_name/0` and overridable `capabilities/0`
- `invoke(channel, method, args \\ %{}, opts \\ [])` — wraps `Vitro.Channel.invoke/5`
- `subscribe(channel, event_name, pid \\ self())` — wraps `Vitro.Channel.subscribe/4`
- `unsubscribe(channel, event_name, pid \\ self())` — wraps `Vitro.Channel.unsubscribe/4`

### Step-by-Step Custom Plugin with Event Streams

```elixir
defmodule MyApp.Plugins.Location do
  @moduledoc """
  Custom location plugin supporting one-shot queries and continuous GPS updates.
  """

  use Vitro.Plugin, name: "my_plugin", capabilities: [:current_position, :watch]

  @spec current_position(GenServer.server(), keyword()) :: {:ok, map()} | {:error, term()}
  def current_position(channel, opts \\ []) when is_list(opts) do
    invoke(channel, "current_position", %{"high_accuracy" => true}, opts)
  end

  @spec start_watching(GenServer.server(), pos_integer(), pid(), keyword()) ::
          :ok | {:error, term()}
  def start_watching(channel, interval_ms \\ 1_000, subscriber \\ self(), opts \\ []) do
    # Subscribe before enabling native emission so no early events are missed.
    :ok = subscribe(channel, "position_changed", subscriber)

    case invoke(channel, "start_watching", %{"interval_ms" => interval_ms}, opts) do
      {:ok, _reply} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @spec stop_watching(GenServer.server(), pid(), keyword()) :: :ok | {:error, term()}
  def stop_watching(channel, subscriber \\ self(), opts \\ []) do
    :ok = unsubscribe(channel, "position_changed", subscriber)

    case invoke(channel, "stop_watching", %{}, opts) do
      {:ok, _reply} -> :ok
      {:error, _reason} = error -> error
    end
  end
end
```

### Handling `Vitro.Channel.invoke/5` Options & Event Messages

- **Direct `Vitro.Channel.invoke/5`:** You can always invoke any channel directly without a wrapper module:
  `Vitro.Channel.invoke(channel, "my_plugin", "ping", %{"seq" => 1}, timeout: 2_000)`
- **Timeouts:** Defaults to `5_000` ms (configurable per channel via `:default_timeout` in `Vitro.Channel.start_link/1`, or per call via `opts: [timeout: ms | :infinity]`). Timed-out calls return `{:error, :timeout}`.
- **Event stream messages:** Subscribed processes receive:
  `{:vitro_channel_event, plugin, event_name, payload}`
  (for example `{:vitro_channel_event, "my_plugin", "position_changed", %{"lat" => 37.77, "lon" => -122.41}}`).
- **Automatic `:DOWN` cleanup:** `Vitro.Channel` monitors every subscribed PID with `Process.monitor/1`. When a subscriber component or task terminates, its subscriptions are pruned automatically with no memory leaks.
- **Supported payload types (`Vitro.Channel.Codec`):** `nil`, `boolean()`, signed 64-bit `integer()`, finite `float()`, valid UTF-8 `String.t()`, `{:bytes, binary()}`, `list()`, and string-keyed `map()` (no structs or atom keys).

---

## 4. Writing and Registering Native Handlers (`VITRO_PLUGIN_ABI_VERSION 1`)

On the native side, [`c_src/vitro_plugin.h`](../../c_src/vitro_plugin.h) and [`c_src/vitro_plugin.c`](../../c_src/vitro_plugin.c) provide a thread-safe, `VITRO_MAX_PLUGINS` (64-slot) plugin registry shared across all platforms.

### 4.1 C Plugin Registry Contract (`c_src/vitro_plugin.h`)

```c
#define VITRO_PLUGIN_ABI_VERSION 1
#define VITRO_MAX_PLUGINS 64

#define VITRO_ERR_NOT_FOUND (-20)
#define VITRO_ERR_INVALID_ARG (-21)

typedef int (*vitro_plugin_handler_fn)(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
);

int vitro_plugin_register(const char *plugin_name, vitro_plugin_handler_fn fn, void *userdata);
int vitro_plugin_unregister(const char *plugin_name);
int vitro_plugin_invoke(
    const char *plugin_name,
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len
);
size_t vitro_plugin_count(void);
void vitro_plugin_reset(void);
```

Key registry guarantees:

- **Thread safety:** Serialized by `pthread_mutex_t` on Unix and `CRITICAL_SECTION` + `INIT_ONCE` on Windows. The mutex is released before invoking `fn`, so handlers may safely re-enter `vitro_plugin_invoke` or `vitro_plugin_register`.
- **Overwrite semantics:** Calling `vitro_plugin_register` with an existing `plugin_name` replaces its handler and `userdata` in place without consuming a second slot.
- **Buffer sizing:** If `out_cap` is too small for the response, set `*out_len` to the required byte count and return `VITRO_ERR_BUFFER_TOO_SMALL` (`-12`).

### 4.2 Objective-C & Swift (macOS / iOS)

See [`c_src/macos/vitro_macos_plugins.m`](../../c_src/macos/vitro_macos_plugins.m) and [`c_src/ios/uikit_plugins.m`](../../c_src/ios/uikit_plugins.m) for the built-in `"haptics"` and `"device_info"` implementations.

#### Objective-C Handler Example

```objc
#import <Foundation/Foundation.h>
#include "vitro_plugin.h"

static int my_plugin_handler(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    (void)args_buf;
    (void)args_len;
    (void)userdata;

    if (method == NULL || out_len == NULL) {
        return VITRO_ERR_NULL_ARG;
    }
    *out_len = 0;

    if (strcmp(method, "ping") != 0) {
        return VITRO_ERR_INVALID_ARG;
    }

    @autoreleasepool {
        const char *reply = "pong=true\n";
        size_t len = strlen(reply);
        *out_len = len;

        if (out_buf == NULL || out_cap < len) {
            return VITRO_ERR_BUFFER_TOO_SMALL;
        }
        memcpy(out_buf, reply, len);
    }

    return VITRO_OK;
}

void my_app_register_plugins(void) {
    (void)vitro_plugin_register("my_plugin", my_plugin_handler, NULL);
}
```

> **UI-thread rule:** On macOS/iOS, Apple frameworks like `NSHapticFeedbackManager`, `UIImpactFeedbackGenerator`, and `UIDevice` should be called on the main queue (`dispatch_sync(dispatch_get_main_queue(), ...)` when `![NSThread isMainThread]`).

#### Swift Handler Example (`@_cdecl`)

Swift exposes C-callable functions to `vitro_plugin_register` using `@_cdecl` (and a bridging header that imports `vitro_plugin.h`):

```swift
import Foundation

@_cdecl("my_swift_plugin_handler")
public func mySwiftPluginHandler(
    _ methodPtr: UnsafePointer<CChar>?,
    _ argsBuf: UnsafePointer<UInt8>?,
    _ argsLen: Int,
    _ outBuf: UnsafeMutablePointer<UInt8>?,
    _ outCap: Int,
    _ outLen: UnsafeMutablePointer<Int>?,
    _ userdata: UnsafeMutableRawPointer?
) -> Int32 {
    guard let methodPtr, let outLen else {
        return -1 // VITRO_ERR_NULL_ARG
    }
    outLen.pointee = 0

    let method = String(cString: methodPtr)
    guard method == "ping" else {
        return -21 // VITRO_ERR_INVALID_ARG
    }

    let reply = Array("pong=true\n".utf8)
    outLen.pointee = reply.count

    guard let outBuf, outCap >= reply.count else {
        return -12 // VITRO_ERR_BUFFER_TOO_SMALL
    }

    reply.withUnsafeBytes { src in
        outBuf.update(from: src.bindMemory(to: UInt8.self).baseAddress!, count: reply.count)
    }
    return 0 // VITRO_OK
}

public func registerMySwiftPlugins() {
    vitro_plugin_register("my_plugin", mySwiftPluginHandler, nil)
}
```

### 4.3 Android (Kotlin + JNI)

Vitro's Android driver ([`c_src/android/android_driver.c`](../../c_src/android/android_driver.c)) stores `JavaVM *` in `JNI_OnLoad` and attaches/detaches native worker threads to a `JNIEnv *` before invoking methods on a Kotlin/Java host bridge object (`host_bridge`). Custom Android plugins plug into the exact same `vitro_plugin_register` registry:

1. **C JNI trampoline:** Register a C `vitro_plugin_handler_fn` with `vitro_plugin_register("my_plugin", android_my_plugin_handler, bridge_ctx)`. Inside the handler, attach the current thread via `(*jvm)->GetEnv(...)` / `AttachCurrentThread(...)`, marshal `method` + `args_buf` (`jstring` + `jbyteArray`), and invoke your Kotlin bridge method (`onPluginInvoke(plugin, method, argsBytes)`).
2. **Kotlin service implementation:** On the Kotlin side, dispatch to Android SDK APIs (`BiometricPrompt`, `EncryptedSharedPreferences`/Keystore, `VibratorManager`, `Intent.ACTION_SEND`, etc.) and return the response `ByteArray` to the C trampoline, which copies it into `out_buf` (or sets `*out_len` and returns `VITRO_ERR_BUFFER_TOO_SMALL`).

Because Kotlin talks through `vitro_plugin_register`, Elixir plugins call the exact same `"biometrics"`, `"secure_storage"`, `"haptics"`, or `"my_plugin"` interface across macOS, iOS, and Android.

### 4.4 Linux & Windows (Pure C)

Linux ([`c_src/linux/vitro_linux_host.c`](../../c_src/linux/vitro_linux_host.c)) and Windows ([`c_src/windows/vitro_windows_host.c`](../../c_src/windows/vitro_windows_host.c)) link `vitro_plugin.c` directly into their native host binaries and register C handlers during startup:

- **Linux:** Register C handlers backed by `libsecret` (`secure_storage`), `xdg-desktop-portal` / D-Bus (`share`), or `uname`/`/etc/os-release`/`GSettings` (`device_info`) via `vitro_plugin_register/3`.
- **Windows:** Register C/C++ handlers backed by Windows DPAPI (`CryptProtectData` for `secure_storage`), Windows Hello (`UserConsentVerifier` for `biometrics`), `GetVersionExW`/`GetUserDefaultLocaleName` (`device_info`), and the DataTransferManager share contract via `vitro_plugin_register/3`—protected automatically by the Windows `CRITICAL_SECTION` registry lock in `vitro_plugin.c`.

```c
#include "vitro_plugin.h"

static int linux_my_plugin_handler(
    const char *method,
    const uint8_t *args_buf,
    size_t args_len,
    uint8_t *out_buf,
    size_t out_cap,
    size_t *out_len,
    void *userdata
) {
    /* Handle method and write reply into out_buf */
    (void)method;
    (void)args_buf;
    (void)args_len;
    (void)out_buf;
    (void)out_cap;
    (void)userdata;
    *out_len = 0;
    return VITRO_OK;
}

void vitro_linux_register_plugins(void) {
    (void)vitro_plugin_register("my_plugin", linux_my_plugin_handler, NULL);
}
```

---

## 5. Deterministic `ExUnit` Testing with `Vitro.Channel.Transport.Memory`

`Vitro.Channel.Transport.Memory` runs in pure Elixir with zero simulators, devices, or native binaries required. It records every wire call (`recorded_calls/1`), exercises real `Vitro.Channel.Codec` binary round-trips, supports slow/dropped calls (`unhandled: :drop`) for timeout tests, and simulates native event streams (`emit_event/4`).

### Complete Working `ExUnit` Example

```elixir
defmodule MyApp.PluginsTest do
  use ExUnit.Case, async: true

  alias Vitro.Channel
  alias Vitro.Channel.Transport.Memory
  alias Vitro.Plugins.{Biometrics, SecureStorage}

  setup do
    transport = start_supervised!(Memory)
    channel = start_supervised!({Channel, transport: transport})
    %{transport: transport, channel: channel}
  end

  test "SecureStorage lifecycle and wire inspection", %{transport: transport, channel: channel} do
    :ok = Memory.register_handler(transport, "secure_storage", SecureStorage.memory_handler())

    assert :ok = SecureStorage.put(channel, "session_id", "abc-123")
    assert {:ok, true} = SecureStorage.has_key?(channel, "session_id")
    assert {:ok, "abc-123"} = SecureStorage.get(channel, "session_id")
    assert :ok = SecureStorage.delete(channel, "session_id")
    assert {:error, :not_found} = SecureStorage.get(channel, "session_id")

    calls = Memory.recorded_calls(transport)
    assert Enum.map(calls, & &1.method) == ["put", "has_key", "get", "delete", "get"]
    assert Enum.all?(calls, &(&1.plugin == "secure_storage"))
  end

  test "Biometrics success and cancellation", %{transport: transport, channel: channel} do
    :ok = Memory.register_handler(transport, "biometrics", Biometrics.memory_handler())
    assert {:ok, :authenticated} = Biometrics.authenticate(channel, "Confirm transfer")

    :ok =
      Memory.register_handler(
        transport,
        "biometrics",
        Biometrics.memory_handler(outcome: :cancelled)
      )

    assert {:error, :cancelled} = Biometrics.authenticate(channel, "Confirm transfer")
  end

  test "custom plugin event streams and automatic :DOWN cleanup", %{
    transport: transport,
    channel: channel
  } do
    parent = self()

    # Subscribe current process and receive simulated native events
    :ok = Channel.subscribe(channel, "my_plugin", "position_changed")
    :ok = Memory.emit_event(transport, "my_plugin", "position_changed", %{"lat" => 37.77})

    assert_receive {:vitro_channel_event, "my_plugin", "position_changed", %{"lat" => 37.77}}

    # Spawn a short-lived subscriber; Channel prunes it automatically on :DOWN
    subscriber =
      spawn(fn ->
        :ok = Channel.subscribe(channel, "my_plugin", "position_changed")
        send(parent, :subscribed)
        receive do: (:stop -> :ok)
      end)

    assert_receive :subscribed
    assert subscriber in Channel.subscribers(channel, "my_plugin", "position_changed")

    ref = Process.monitor(subscriber)
    send(subscriber, :stop)
    assert_receive {:DOWN, ^ref, :process, ^subscriber, :normal}

    # Synchronize with the channel GenServer before asserting pruned subscribers
    refute subscriber in Channel.subscribers(channel, "my_plugin", "position_changed")
  end

  test "call timeout when transport drops a call" do
    silent_transport = start_supervised!({Memory, id: :silent, unhandled: :drop})
    channel = start_supervised!({Channel, id: :timeout_chan, transport: silent_transport})

    assert {:error, :timeout} = Channel.invoke(channel, "my_plugin", "slow_op", %{}, timeout: 25)
  end
end
```

### Related Documentation

- [Architecture Guide](../architecture.md) — Core 7-primitive UI pipeline and Port/NIF internals.
- [Frozen C ABI v1 Specification](../spec/c_abi_v1.md) — Stable `VITRO_ABI_VERSION 1` UI/event contract.
- [Writing a Platform Driver](writing_a_driver.md) — Implementing a full `Vitro.Driver` OS backend.
- [Testing, Debugging & Performance](testing_and_debugging.md) — Headless UI testing with `Vitro.Driver.Memory`.
