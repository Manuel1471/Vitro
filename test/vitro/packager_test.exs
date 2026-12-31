defmodule Vitro.PackagerTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias Vitro.Packager
  alias Vitro.Packager.Config

  defmodule SampleApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{}

    @impl true
    def render(_state), do: Vitro.Node.window(title: "Sample")
  end

  setup do
    tmp_dir =
      Path.join(System.tmp_dir!(), "vitro_packager_test_#{System.unique_integer([:positive])}")

    File.mkdir_p!(tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
    end)

    {:ok, tmp_dir: tmp_dir}
  end

  describe "Config and template generation" do
    test "validates config, provides default_strip_otp_apps, and renders plist/desktop/manifest" do
      stripped = Packager.default_strip_otp_apps()
      for app <- [:wx, :observer, :debugger, :mnesia], do: assert(app in stripped)

      assert {:error, _} = Packager.config(name: "OnlyName")
      assert {:error, _} = Packager.config(app_module: SampleApp)

      assert {:ok, %Config{} = cfg} =
               Packager.config(name: "My App", app_module: SampleApp, target: :macos)

      assert cfg.name == "My App"

      assert cfg.bundle_id == "dev.vitro.my_app" or
               String.starts_with?(cfg.bundle_id, "dev.vitro.")

      assert cfg.version == "0.1.0"
      assert cfg.strip_otp_apps == stripped
      assert cfg.dry_run == false

      plist = Packager.info_plist(cfg)
      assert plist =~ "CFBundleName"
      assert plist =~ "CFBundleIdentifier"
      assert plist =~ "CFBundleVersion"
      assert plist =~ "CFBundleExecutable"
      assert plist =~ "NSHighResolutionCapable"

      desktop = Packager.desktop_entry(%{cfg | target: :linux})
      assert desktop =~ "[Desktop Entry]"
      assert desktop =~ "My App"

      manifest = Packager.windows_manifest(%{cfg | target: :windows})
      assert manifest =~ "PerMonitorV2" or manifest =~ "dpiAwareness"
    end
  end

  describe "Packager.build/1" do
    test "dry_run: true plans files without writing to disk", %{tmp_dir: tmp_dir} do
      assert {:ok, result} =
               Packager.build(
                 name: "DryApp",
                 app_module: SampleApp,
                 target: :macos,
                 output_dir: tmp_dir,
                 dry_run: true
               )

      assert result.target == :macos
      assert result.dry_run == true
      assert result.files != []
      refute File.exists?(result.bundle_path)
    end

    test "builds real macOS .app, Linux .AppDir, and Windows portable bundles", %{
      tmp_dir: tmp_dir
    } do
      # macOS bundle
      assert {:ok, mac_res} =
               Packager.build(
                 name: "VitroDemo",
                 app_module: SampleApp,
                 target: :macos,
                 output_dir: Path.join(tmp_dir, "mac")
               )

      assert mac_res.target == :macos
      assert String.ends_with?(mac_res.bundle_path, "VitroDemo.app")
      plist_path = Path.join(mac_res.bundle_path, "Contents/Info.plist")
      assert File.regular?(plist_path)
      assert File.read!(plist_path) =~ "NSHighResolutionCapable"

      macos_dir = Path.join(mac_res.bundle_path, "Contents/MacOS")
      [launcher] = File.ls!(macos_dir)
      launcher_path = Path.join(macos_dir, launcher)
      assert File.regular?(launcher_path)

      if match?({:unix, _}, :os.type()) do
        assert (File.stat!(launcher_path).mode &&& 0o111) != 0
      end

      resources_dir = Path.join(mac_res.bundle_path, "Contents/Resources")
      assert File.dir?(resources_dir)

      if Vitro.Driver.Platform.current_os() == :macos do
        assert File.regular?(Path.join(resources_dir, "vitro_macos_host"))
        assert File.regular?(Path.join(resources_dir, "vitro_macos_nif.so"))
      end

      # Linux AppDir
      assert {:ok, lin_res} =
               Packager.build(
                 name: "VitroDemo",
                 app_module: SampleApp,
                 target: :linux,
                 output_dir: Path.join(tmp_dir, "lin")
               )

      assert lin_res.target == :linux
      assert String.ends_with?(lin_res.bundle_path, "VitroDemo.AppDir")
      apprun_path = Path.join(lin_res.bundle_path, "AppRun")
      assert File.regular?(apprun_path)

      if match?({:unix, _}, :os.type()) do
        assert (File.stat!(apprun_path).mode &&& 0o111) != 0
      end

      assert File.dir?(Path.join(lin_res.bundle_path, "usr/bin"))
      assert File.dir?(Path.join(lin_res.bundle_path, "usr/lib"))

      # Windows portable bundle
      assert {:ok, win_res} =
               Packager.build(
                 name: "VitroDemo",
                 app_module: SampleApp,
                 target: :windows,
                 output_dir: Path.join(tmp_dir, "win")
               )

      assert win_res.target == :windows
      assert String.ends_with?(win_res.bundle_path, "VitroDemo-windows")
      assert File.regular?(Path.join(win_res.bundle_path, "manifest.xml"))
      assert File.dir?(Path.join(win_res.bundle_path, "priv"))
      assert Enum.any?(File.ls!(win_res.bundle_path), &String.ends_with?(&1, ".bat"))
    end
  end
end
