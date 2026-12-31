defmodule Vitro.V1EcosystemTest do
  use ExUnit.Case, async: true

  alias Vitro.Auth
  alias Vitro.Mobile.Packager, as: MobilePackager
  alias Vitro.Node
  alias Vitro.Precompiled
  alias Vitro.Widgets.Advanced

  defp collect_nodes(%Node{} = node) do
    [node | Enum.flat_map(node.children, &collect_nodes/1)]
  end

  describe "Mix.Tasks.Vitro.New project scaffolding" do
    test "generates a complete, syntactically valid Vitro project in tmp_dir" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_new_test_#{System.unique_integer([:positive])}")

      project_dir = Path.join(tmp_dir, "demo_app")
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      assert {:ok, res} = Mix.Tasks.Vitro.New.generate(project_dir, module: "DemoApp")
      assert res.app == :demo_app
      assert res.module == DemoApp
      assert res.app_module == DemoApp.App

      expected_files = [
        "mix.exs",
        ".formatter.exs",
        "lib/demo_app.ex",
        "lib/demo_app/app.ex",
        "test/test_helper.exs",
        "test/demo_app_test.exs",
        "README.md"
      ]

      for rel <- expected_files do
        path = Path.join(project_dir, rel)
        assert File.regular?(path), "expected #{rel} to exist"
        content = File.read!(path)
        assert byte_size(content) > 0

        if Path.extname(rel) in [".ex", ".exs"] do
          Code.string_to_quoted!(content, file: path)
        end
      end

      assert File.read!(Path.join(project_dir, "lib/demo_app/app.ex")) =~ "defmodule DemoApp.App"
    end
  end

  describe "Vitro.Precompiled artifact resolver & SHA256 verification" do
    test "resolves target triples, filenames, URLs, and verifies SHA256 checksums" do
      assert is_binary(Precompiled.target_triple())
      assert Precompiled.target_triple({:unix, :darwin}, "aarch64") == "aarch64-apple-darwin"
      assert Precompiled.target_triple({:unix, :darwin}, "x86_64") == "x86_64-apple-darwin"
      assert Precompiled.target_triple({:unix, :linux}, "x86_64") == "x86_64-unknown-linux-gnu"
      assert Precompiled.target_triple({:unix, :linux}, "aarch64") == "aarch64-unknown-linux-gnu"
      assert Precompiled.target_triple({:win32, :nt}, "x86_64") == "x86_64-pc-windows-gnu"

      filename = Precompiled.artifact_filename("0.1.0", "aarch64-apple-darwin")
      assert filename == "vitro-native-v0.1.0-aarch64-apple-darwin.tar.gz"

      url = Precompiled.download_url("0.1.0", "aarch64-apple-darwin")

      assert url ==
               "https://github.com/Manuel1471/Vitro/releases/download/v0.1.0/vitro-native-v0.1.0-aarch64-apple-darwin.tar.gz"

      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_precompiled_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      sample = Path.join(tmp_dir, filename)
      File.write!(sample, "vitro native tarball bytes")

      assert {:ok, hex} = Precompiled.sha256_file(sample)
      assert byte_size(hex) == 64
      assert :ok = Precompiled.verify_checksum(sample, hex)

      assert {:error, :checksum_mismatch} =
               Precompiled.verify_checksum(sample, String.duplicate("0", 64))

      sums = Precompiled.generate_checksums([sample])
      assert sums =~ hex
      assert sums =~ filename
    end
  end

  describe "Vitro.Mobile.Packager offline iOS and Android packaging" do
    test "plans dry_run and builds real iOS .app and Android project layouts" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_mobile_pkg_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      assert MobilePackager.mobile_vm_args(:ios) =~ "--disable-jit"

      assert {:ok, dry_res} =
               MobilePackager.build(
                 name: "OfflineApp",
                 app_module: Vitro,
                 platform: :ios,
                 output_dir: Path.join(tmp_dir, "dry"),
                 dry_run: true
               )

      assert dry_res.platform == :ios
      assert dry_res.dry_run == true
      assert dry_res.files != []
      refute File.exists?(dry_res.bundle_path)

      # Real iOS build
      assert {:ok, ios_res} =
               MobilePackager.build(
                 name: "OfflineApp",
                 app_module: Vitro,
                 platform: :ios,
                 output_dir: Path.join(tmp_dir, "ios")
               )

      assert String.ends_with?(ios_res.bundle_path, "OfflineApp.app")
      plist = File.read!(Path.join(ios_res.bundle_path, "Info.plist"))
      assert plist =~ "LSRequiresIPhoneOS"
      assert plist =~ "UILaunchScreen"
      assert plist =~ "CFBundleURLTypes"
      assert File.read!(Path.join(ios_res.bundle_path, "erts_config.args")) =~ "--disable-jit"
      assert File.dir?(Path.join(ios_res.bundle_path, "release"))

      # Real Android build
      assert {:ok, and_res} =
               MobilePackager.build(
                 name: "OfflineApp",
                 app_module: Vitro,
                 platform: :android,
                 output_dir: Path.join(tmp_dir, "android")
               )

      assert String.ends_with?(and_res.bundle_path, "OfflineApp-android")
      manifest = File.read!(Path.join(and_res.bundle_path, "AndroidManifest.xml"))
      assert manifest =~ "<intent-filter"
      assert File.regular?(Path.join(and_res.bundle_path, "build.gradle"))
      assert File.dir?(Path.join(and_res.bundle_path, "src/main/jniLibs/arm64-v8a"))
      assert File.dir?(Path.join(and_res.bundle_path, "src/main/assets/release"))
      assert File.regular?(Path.join(and_res.bundle_path, "erts_config.args"))
    end
  end

  describe "Vitro.Auth OAuth and Browser" do
    test "generates state, builds/parses callback URLs, rejects unsafe schemes, and records Browser.Memory URLs" do
      st1 = Auth.generate_state()
      st2 = Auth.generate_state()
      assert is_binary(st1) and byte_size(st1) >= 16
      assert st1 != st2

      auth_url =
        Auth.build_authorize_url("https://auth.vitro.dev/oauth/authorize", %{
          client_id: "vitro_cli",
          redirect_uri: "vitro://callback",
          state: st1
        })

      assert String.starts_with?(auth_url, "https://auth.vitro.dev/oauth/authorize?")
      assert auth_url =~ "client_id=vitro_cli"
      assert auth_url =~ "state=#{st1}"

      assert {:ok, parsed} =
               Auth.parse_callback_url("vitro://callback?code=auth_code_1&state=#{st1}", st1)

      assert parsed.code == "auth_code_1"
      assert parsed.state == st1

      assert {:error, _} =
               Auth.parse_callback_url("vitro://callback?code=auth_code_1&state=wrong", st1)

      assert {:error, _} =
               Auth.parse_callback_url(
                 "vitro://callback?error=access_denied&error_description=User+cancelled"
               )

      {:ok, browser} = start_supervised(Auth.Browser.Memory)
      assert :ok = Auth.Browser.Memory.open_url(browser, auth_url)
      assert {:error, _} = Auth.Browser.Memory.open_url(browser, "javascript:alert(1)")
      assert {:error, _} = Auth.Browser.Memory.open_url(browser, "file:///etc/passwd")

      assert {:error, _} =
               Auth.Browser.System.open_url(Auth.Browser.System, "javascript:alert(1)")

      assert {:error, _} = Auth.Browser.System.open_url(Auth.Browser.System, "file:///etc/passwd")
    end
  end

  describe "Vitro.Widgets.Advanced accessibility labels and roles" do
    test "sets a11y_role: :button and exact a11y_label on data_table headers, date_picker, and color_picker" do
      cols = [
        %{key: :id, label: "ID", width: 80},
        %{key: :service, label: "Service", width: 160}
      ]

      table =
        Advanced.data_table(cols, [%{id: 1, service: "api"}],
          sort_by: :id,
          sort_dir: :asc,
          on_sort: :sort
        )

      table_buttons =
        table
        |> collect_nodes()
        |> Enum.filter(&(&1.visual[:a11y_role] == :button))
        |> Enum.map(& &1.visual[:a11y_label])

      assert "ID ▲" in table_buttons
      assert "Service" in table_buttons

      dp =
        Advanced.date_picker(~D[2024-02-29],
          on_prev_month: :prev,
          on_next_month: :next,
          on_select: :pick_day
        )

      dp_buttons =
        dp
        |> collect_nodes()
        |> Enum.filter(&(&1.visual[:a11y_role] == :button))
        |> Enum.map(& &1.visual[:a11y_label])

      assert "Previous Month" in dp_buttons
      assert "Next Month" in dp_buttons
      assert "2024-02-29" in dp_buttons

      cp = Advanced.color_picker({:rgba, 56, 189, 248, 255}, on_select: :pick_color)

      cp_buttons =
        cp
        |> collect_nodes()
        |> Enum.filter(&(&1.visual[:a11y_role] == :button))
        |> Enum.map(& &1.visual[:a11y_label])

      assert Enum.any?(cp_buttons, &String.starts_with?(&1, "#"))
    end
  end

  describe "native macOS dialogs CLI helper" do
    @tag :macos
    test "priv/vitro_macos_dialogs --version returns version 1" do
      bin_path = Path.join(:code.priv_dir(:vitro) |> to_string(), "vitro_macos_dialogs")
      assert File.regular?(bin_path)
      assert {"vitro_macos_dialogs 1\n", 0} = System.cmd(bin_path, ["--version"])
    end
  end
end
