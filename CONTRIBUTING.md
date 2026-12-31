# Contributing to Vitro

Thank you for your interest in contributing to Vitro! Vitro keeps **90%+ of its framework in pure Elixir** with **zero external Hex dependencies** (`deps: []` in [mix.exs](mix.exs)) and communicates with thin, stateless OS drivers over a frozen C ABI (`VITRO_ABI_VERSION 1` in [c_src/vitro_driver.h](c_src/vitro_driver.h)).

---

## Development Environment Setup

### Common Prerequisites

- **Elixir:** `~> 1.18` (CI runs Elixir `1.18`)
- **Erlang/OTP:** `28`
- **Git**

Verify your BEAM toolchain:

```bash
elixir --version
```

### macOS (AppKit + CoreText + iOS Simulator)

1. Install Xcode or Xcode Command Line Tools (`/usr/bin/clang`, Cocoa/CoreText/CoreGraphics frameworks):

   ```bash
   xcode-select --install
   ```

2. Build the native macOS NIF (`priv/vitro_macos_nif.so`), AppKit host (`priv/vitro_macos_host`), and native dialogs helper (`priv/vitro_macos_dialogs`):

   ```bash
   make -C c_src all
   # or via Mix:
   mix vitro.compile_native
   ```

3. Verify the macOS host binary and C protocol fuzzer:

   ```bash
   ./priv/vitro_macos_host --version
   make -C c_src test_c
   ```

4. *(Optional)* Build the iOS Simulator host (`priv/VitroIOSHost.app`) if Xcode with an iOS Simulator SDK is installed:

   ```bash
   bash c_src/ios/build_ios_sim.sh
   ```

### Linux (GTK4 + Pango + Cairo)

1. Install GTK4, Pango/Cairo development headers, `pkg-config`, and a C11 compiler (`gcc` or `clang`):

   ```bash
   sudo apt-get update
   sudo apt-get install -y libgtk-4-dev libpango1.0-dev libcairo2-dev pkg-config clang
   ```

2. Build the Linux native NIF (`priv/vitro_linux_nif.so`) and GTK4 host (`priv/vitro_linux_host`):

   ```bash
   make -C c_src/linux all
   ./priv/vitro_linux_host --version
   ```

3. Run the C protocol tests and ASan/UBSan fuzzer:

   ```bash
   clang -std=c11 -O1 -g -fsanitize=address,undefined -fno-omit-frame-pointer \
     -Wall -Wextra -Werror -Ic_src \
     -o priv/test_protocol c_src/test_protocol.c c_src/vitro_protocol.c -lm \
     && ./priv/test_protocol && rm -f priv/test_protocol
   ```

### Windows (MSYS2 UCRT64 + Win32 / DirectWrite / GDI)

1. Install [MSYS2](https://www.msys2.org/) and open a **UCRT64** shell (matching CI's `msystem: UCRT64`). Install the UCRT64 GCC toolchain and `make`:

   ```bash
   pacman -S --needed mingw-w64-ucrt-x86_64-gcc make
   ```

2. Resolve your Erlang `ERTS_INCLUDE_DIR` and build the Windows NIF (`priv/vitro_windows_nif.dll`) and Win32 host (`priv/vitro_windows_host.exe`):

   ```bash
   export ERTS_INCLUDE_DIR=$(erl -noshell -eval 'io:format("~s/erts-~s/include~n", [code:root_dir(), erlang:system_info(version)]), halt().')
   make -C c_src/windows all
   ./priv/vitro_windows_host.exe --version
   ```

---

## Coding Rules & Architectural Constraints

1. **Zero External Dependencies (`deps: []`):**
   - `deps/0` in [mix.exs](mix.exs) must remain empty (`[]`). Vitro must compile and run its full test suite completely offline without Hex packages.
   - Use Erlang/OTP standard library modules (e.g., `:ets`, `:atomics`, `:erl_tar`, `:httpc`, `:crypto`, `:public_key`) instead of adding third-party dependencies.
2. **Pure Elixir First, Thin Native Drivers:**
   - Keep UI state, diffing, Flexbox layout, themes, widgets, and OTP supervision in `lib/vitro/`.
   - Native code in `c_src/` must stay minimal, stateless, and free of business logic, adhering strictly to `VITRO_ABI_VERSION 1` ([docs/spec/c_abi_v1.md](docs/spec/c_abi_v1.md) and [docs/spec/protocol.md](docs/spec/protocol.md)).
3. **Formatting & Strict Compilation:**
   - Elixir code must pass `mix format --check-formatted` (configured in [.formatter.exs](.formatter.exs)).
   - Elixir compilation must pass `mix compile --warnings-as-errors` with zero warnings.
   - C and Objective-C code compiles with `-std=c11 -O2 -Wall -Wextra -Werror` (and `-fobjc-arc` for Objective-C). Keep zero compiler warnings across macOS Clang, Linux GCC/Clang, and Windows MinGW UCRT64.
4. **Native Memory Safety & Fuzzing:**
   - All changes touching `c_src/vitro_protocol.*`, NIFs, or binary framing must pass the ASan/UBSan protocol test suite and 10,000-input deterministic fuzzer (`make -C c_src test_c`).
   - Note: On macOS Darwin 25 (`uname -r` major `25`), [c_src/Makefile](c_src/Makefile) automatically uses `-fsanitize=undefined` paired with `DYLD_INSERT_LIBRARIES=/usr/lib/libgmalloc.dylib`.
5. **Testing:**
   - Run the full suite on macOS: `mix test`
   - Run the cross-platform headless suite on Linux/Windows (or to verify non-macOS CI parity): `mix test --exclude macos`
   - Write headless `ExUnit` tests against `Vitro.Driver.Memory` whenever adding UI, reconciler, layout, runtime, or ecosystem features, and tag macOS-specific native NIF/host tests with `@tag :macos`.
6. **Documentation Integrity:**
   - Keep guides, specs, [README.md](README.md), and [CHANGELOG.md](CHANGELOG.md) accurate against the actual Mix tasks, module APIs, and benchmarks. Ensure all relative Markdown links resolve to existing files.

---

## Verification Commands

Run these checks locally before opening a pull request:

```bash
# 1. Native build + C ASan/UBSan fuzzer (macOS)
make -C c_src clean && make -C c_src all && make -C c_src test_c
./priv/vitro_macos_host --version

# 2. Elixir formatting & strict compiler check
mix format --check-formatted
mix compile --warnings-as-errors

# 3. Elixir tests (full on macOS, or --exclude macos on Linux/Windows)
mix test
mix test --exclude macos
```

---

## Pull Request Checklist

Before submitting your PR, verify every item below:

- [ ] **Zero external deps:** `mix.exs` still defines `deps: []`.
- [ ] **Formatted:** `mix format --check-formatted` exits with `0`.
- [ ] **Zero warnings:** `mix compile --warnings-as-errors` and native builds (`-Wall -Wextra -Werror`) pass with zero warnings.
- [ ] **C safety gate:** `make -C c_src test_c` passes if any file in `c_src/` was touched.
- [ ] **Tests pass:** `mix test` (and `mix test --exclude macos`) passes with 0 failures; new behavior includes `ExUnit` tests.
- [ ] **Docs updated:** Relevant guides/specs and [CHANGELOG.md](CHANGELOG.md) (`[Unreleased]` or release section) are updated with valid relative links.
- [ ] **License compatibility:** Contributions are compatible with the project's [GPL-3.0 license](LICENSE).
