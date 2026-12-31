defmodule Vitro.MobileBridgeAndA11yTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Mobile.Bridge
  alias Vitro.Packager
  alias Vitro.Primitive
  alias Vitro.Protocol

  describe "Vitro.Mobile.Bridge.Memory" do
    test "supports permissions, haptics, share, notifications, and biometrics" do
      {:ok, bridge} =
        start_supervised({
          Bridge.Memory,
          permissions: %{camera: :undetermined}, biometrics: {:ok, :authenticated}
        })

      assert {:ok, :undetermined} = Bridge.Memory.check_permission(bridge, :camera)
      assert {:ok, :granted} = Bridge.Memory.request_permission(bridge, :camera)
      assert {:ok, :granted} = Bridge.Memory.check_permission(bridge, :camera)

      assert :ok = Bridge.Memory.haptic(bridge, :medium)
      assert :ok = Bridge.Memory.haptic(bridge, :success)
      assert Bridge.Memory.haptics(bridge) == [:medium, :success]

      assert :ok = Bridge.Memory.share(bridge, %{text: "Hello Vitro", url: "https://vitro.dev"})
      assert [%{text: "Hello Vitro", url: "https://vitro.dev"}] = Bridge.Memory.shares(bridge)

      assert :ok =
               Bridge.Memory.schedule_notification(bridge, %{
                 id: "notif_1",
                 title: "Build Ready",
                 body: "All tests pass",
                 delay_ms: 500
               })

      assert [%{id: "notif_1"}] = Bridge.Memory.notifications(bridge)

      assert {:ok, :authenticated} = Bridge.Memory.authenticate_biometrics(bridge, "Unlock")

      assert [%{reason: "Unlock", outcome: {:ok, :authenticated}}] =
               Bridge.Memory.biometric_requests(bridge)

      {:ok, fail_bridge} =
        start_supervised({Bridge.Memory, biometrics: {:error, :cancelled}}, id: :fail_bridge)

      assert {:error, :cancelled} = Bridge.Memory.authenticate_biometrics(fail_bridge, "Unlock")
    end
  end

  describe "Accessibility, Shadow, and Drop props in Primitive, Protocol, and C NIF" do
    test "categorizes new props and round-trips through Protocol and C NIF validate_batch/1" do
      for prop <- [:a11y_label, :a11y_role, :shadow_opacity, :shadow_radius, :shadow_offset_y] do
        assert Primitive.prop_category(prop) == :visual
      end

      assert Primitive.prop_category(:on_drop) == :event

      ops = [
        {:create_node, 1, :window},
        {:create_node, 2, :view},
        {:update_props, 2,
         %{
           a11y_label: "Submit Order",
           a11y_role: "button",
           shadow_opacity: 0.25,
           shadow_radius: 12.0,
           shadow_offset_y: 4.0,
           background_color: {:rgba, 56, 189, 248, 255},
           border_radius: 10.0
         }},
        {:insert_child, 1, 2, 0},
        {:commit_batch, 1}
      ]

      bin = Protocol.encode_batch!(ops)
      assert {:ok, decoded} = Protocol.decode_batch(bin)
      assert {:update_props, 2, props} = Enum.at(decoded, 2)
      assert props[:a11y_label] == "Submit Order"
      assert props[:a11y_role] == "button"
      assert_in_delta props[:shadow_opacity], 0.25, 1.0e-6
      assert_in_delta props[:shadow_radius], 12.0, 1.0e-6
      assert_in_delta props[:shadow_offset_y], 4.0, 1.0e-6

      if NIF.loaded?() do
        assert :ok = NIF.validate_batch(bin)
      end
    end
  end

  describe "Vitro.Packager.desktop_vm_args/0" do
    test "embeds tuned ERTS flags in macOS, Linux, and Windows launcher scripts" do
      vm_args = Packager.desktop_vm_args()
      assert is_binary(vm_args)
      assert vm_args =~ "+S 2:2"
      assert vm_args =~ "+sbwt none"

      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_vmargs_pkg_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      # macOS
      {:ok, mac} =
        Packager.build(
          name: "TunedApp",
          app_module: Vitro,
          target: :macos,
          output_dir: Path.join(tmp_dir, "mac")
        )

      [mac_exe] = File.ls!(Path.join(mac.bundle_path, "Contents/MacOS"))
      mac_exe_path = Path.join([mac.bundle_path, "Contents/MacOS", mac_exe])
      mac_script = File.read!(mac_exe_path)
      assert mac_script =~ "+S 2:2"

      if match?({:unix, _}, :os.type()) do
        assert (File.stat!(mac_exe_path).mode &&& 0o111) != 0
      end

      # Linux
      {:ok, lin} =
        Packager.build(
          name: "TunedApp",
          app_module: Vitro,
          target: :linux,
          output_dir: Path.join(tmp_dir, "lin")
        )

      lin_script = File.read!(Path.join(lin.bundle_path, "AppRun"))
      assert lin_script =~ "+S 2:2"

      # Windows
      {:ok, win} =
        Packager.build(
          name: "TunedApp",
          app_module: Vitro,
          target: :windows,
          output_dir: Path.join(tmp_dir, "win")
        )

      bat_file = Enum.find(File.ls!(win.bundle_path), &String.ends_with?(&1, ".bat"))
      win_script = File.read!(Path.join(win.bundle_path, bat_file))
      assert win_script =~ "+S 2:2"
    end
  end
end
