defmodule Vitro.MultiplatformParityTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Linux
  alias Vitro.Driver.Memory
  alias Vitro.Driver.Platform
  alias Vitro.Driver.Windows
  alias Vitro.Protocol
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  describe "Vitro.Driver.Platform" do
    test "detects current OS, default driver, and resolves all supported targets" do
      expected_os =
        case :os.type() do
          {:unix, :darwin} -> :macos
          {:unix, :linux} -> :linux
          {:win32, _} -> :windows
          _ -> :unknown
        end

      assert Platform.current_os() == expected_os

      expected_default =
        case expected_os do
          :macos -> Vitro.Driver.MacOS
          :linux -> Vitro.Driver.Linux
          :windows -> Vitro.Driver.Windows
          :unknown -> Memory
        end

      assert Platform.default_driver() == expected_default

      targets = Platform.supported_targets()
      for t <- [:macos, :linux, :windows, :ios, :android, :memory], do: assert(t in targets)

      assert {:ok, Vitro.Driver.MacOS} = Platform.driver_for(:macos)
      assert {:ok, Vitro.Driver.Linux} = Platform.driver_for(:linux)
      assert {:ok, Vitro.Driver.Windows} = Platform.driver_for(:windows)
      assert {:ok, Vitro.Driver.IOS} = Platform.driver_for(:ios)
      assert {:ok, Vitro.Driver.Android} = Platform.driver_for(:android)
      assert {:ok, Vitro.Driver.Memory} = Platform.driver_for(:memory)
      assert {:error, {:unsupported_target, :amiga}} = Platform.driver_for(:amiga)
    end
  end

  describe "Vitro.Driver.Linux and Vitro.Driver.Windows headless contracts" do
    test "implement Vitro.Driver behaviour in launch_host: false mode" do
      batch = Protocol.encode_batch!([{:create_node, 1, :window}, {:commit_batch, 1}])
      queries = [Query.new(text: "Cross-platform", font_size: 14.0)]

      for {mod, id} <- [{Linux, :linux_headless}, {Windows, :windows_headless}] do
        {:ok, drv} = start_supervised({mod, launch_host: false}, id: id)
        assert {:error, :host_not_running} = mod.apply_batch(drv, batch)
        assert {:ok, [%Result{} = res]} = mod.measure_text(drv, queries)
        assert res.width > 0.0

        assert :ok = mod.subscribe(drv, self())
        assert :ok = mod.unsubscribe(drv, self())
      end
    end
  end

  describe "C ABI v1 header conformance in Linux and Windows native drivers" do
    test "c_src/linux/* and c_src/windows/* exist and include vitro_driver.h / vitro_protocol.h" do
      root = Path.expand("../..", __DIR__)

      linux_files = [
        "c_src/linux/gtk4_driver.h",
        "c_src/linux/gtk4_driver.c",
        "c_src/linux/pango_measurer.c",
        "c_src/linux/vitro_linux_host.c",
        "c_src/linux/Makefile"
      ]

      windows_files = [
        "c_src/windows/win32_driver.h",
        "c_src/windows/win32_driver.c",
        "c_src/windows/dwrite_measurer.c",
        "c_src/windows/vitro_windows_host.c",
        "c_src/windows/Makefile"
      ]

      for rel <- linux_files ++ windows_files do
        path = Path.join(root, rel)
        assert File.regular?(path), "expected #{rel} to exist"
        assert byte_size(File.read!(path)) > 0
      end

      linux_hdr = File.read!(Path.join(root, "c_src/linux/gtk4_driver.h"))
      linux_src = File.read!(Path.join(root, "c_src/linux/gtk4_driver.c"))
      assert linux_hdr =~ "vitro_driver.h" or linux_src =~ "vitro_driver.h"
      assert linux_src =~ "vitro_protocol.h" or linux_hdr =~ "vitro_protocol.h"

      win_hdr = File.read!(Path.join(root, "c_src/windows/win32_driver.h"))
      win_src = File.read!(Path.join(root, "c_src/windows/win32_driver.c"))
      assert win_hdr =~ "vitro_driver.h" or win_src =~ "vitro_driver.h"
      assert win_src =~ "vitro_protocol.h" or win_hdr =~ "vitro_protocol.h"
    end

    test "all 5 native drivers handle visual parity props and all 6 Canvas 2D opcodes (0x01..0x06)" do
      root = Path.expand("../..", __DIR__)

      driver_paths = [
        "c_src/macos/appkit_driver.m",
        "c_src/ios/uikit_driver.m",
        "c_src/linux/gtk4_driver.c",
        "c_src/windows/win32_driver.c",
        "c_src/android/android_driver.c"
      ]

      for rel <- driver_paths do
        src = File.read!(Path.join(root, rel))

        for prop <- ["background_gradient", "text_overflow", "tabular_nums", "symbol"] do
          assert src =~ prop, "expected #{rel} to handle #{prop}"
        end

        for opcode <- ["0x01", "0x02", "0x03", "0x04", "0x05", "0x06"] do
          assert src =~ opcode, "expected #{rel} to handle Canvas 2D opcode #{opcode}"
        end
      end
    end
  end
end
