defmodule Mix.Tasks.Vitro.Mobile do
  @moduledoc """
  Checks mobile toolchain availability (Xcode/iOS SDK and Android NDK),
  builds mobile native libraries, or packages offline iOS/Android bundles.

  ## Usage

      mix vitro.mobile --ios --check
      mix vitro.mobile --android --check
      mix vitro.mobile --ios --android --check
      mix vitro.mobile --ios --build
      mix vitro.mobile --android --build
      mix vitro.mobile --ios --package [--name NAME] [--app MODULE] [--output DIR] [--dry-run]
      mix vitro.mobile --android --package [--name NAME] [--app MODULE] [--output DIR] [--dry-run]
  """

  use Mix.Task

  alias Vitro.Mobile.Packager

  @shortdoc "Checks iOS/Android toolchains, builds native libs, or packages offline mobile bundles"

  @ios_sources [
    "c_src/ios/uikit_driver.h",
    "c_src/ios/uikit_driver.m",
    "c_src/ios/build_ios.sh"
  ]

  @android_sources [
    "c_src/android/android_driver.h",
    "c_src/android/android_driver.c",
    "c_src/android/build_android.sh"
  ]

  @switches [
    ios: :boolean,
    android: :boolean,
    check: :boolean,
    build: :boolean,
    package: :boolean,
    name: :string,
    app: :string,
    output: :string,
    dry_run: :boolean,
    version: :string,
    bundle_id: :string,
    min_sdk: :string
  ]

  @aliases [
    n: :name,
    a: :app,
    o: :output
  ]

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} =
      OptionParser.parse(args, strict: @switches, aliases: @aliases)

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.mobile: #{inspect(invalid)}")
    end

    if positional != [] do
      Mix.raise("Unexpected positional arguments for mix vitro.mobile: #{inspect(positional)}")
    end

    ios? = Keyword.get(opts, :ios, false)
    android? = Keyword.get(opts, :android, false)
    check? = Keyword.get(opts, :check, false)
    build? = Keyword.get(opts, :build, false)
    package? = Keyword.get(opts, :package, false)

    target_ios? = ios? || (!ios? and !android?)
    target_android? = android? || (!ios? and !android?)

    cond do
      package? and not check? ->
        platforms =
          []
          |> maybe_append_platform(target_ios?, :ios)
          |> maybe_append_platform(target_android?, :android)

        run_package(platforms, opts)

      build? and not check? ->
        if target_ios?, do: run_build("c_src/ios/build_ios.sh", "iOS")
        if target_android?, do: run_build("c_src/android/build_android.sh", "Android")

      true ->
        if target_ios?, do: report_ios(check_ios())
        if target_android?, do: report_android(check_android())
    end

    :ok
  end

  @doc """
  Inspects local Xcode / iOS SDK availability and `c_src/ios/*` sources without raising.
  """
  @spec check_ios() :: map()
  def check_ios do
    xcrun = System.find_executable("xcrun")
    iphoneos_sdk = query_xcrun_sdk(xcrun, "iphoneos")
    iphonesim_sdk = query_xcrun_sdk(xcrun, "iphonesimulator")
    sources_ok = Enum.all?(@ios_sources, &File.regular?/1)

    %{
      platform: :ios,
      xcrun: xcrun,
      iphoneos_sdk: iphoneos_sdk,
      iphonesimulator_sdk: iphonesim_sdk,
      sources_present: sources_ok,
      ready: sources_ok and iphoneos_sdk != nil
    }
  end

  @doc """
  Inspects local Android NDK availability and `c_src/android/*` sources without raising.
  """
  @spec check_android() :: map()
  def check_android do
    ndk_path = find_android_ndk()
    ndk_build = System.find_executable("ndk-build")
    sources_ok = Enum.all?(@android_sources, &File.regular?/1)

    %{
      platform: :android,
      ndk_path: ndk_path,
      ndk_build: ndk_build,
      sources_present: sources_ok,
      ready: sources_ok and (ndk_path != nil or ndk_build != nil)
    }
  end

  ## Private Helpers

  defp maybe_append_platform(list, true, platform), do: list ++ [platform]
  defp maybe_append_platform(list, false, _platform), do: list

  defp run_package(platforms, cli_opts) do
    defaults = read_project_defaults()
    merged = merge_package_cli_opts(defaults, cli_opts)

    Enum.each(platforms, fn platform ->
      case Packager.build(Map.put(merged, :platform, platform)) do
        {:ok, result} ->
          print_package_summary(result)

        {:error, reason} ->
          Mix.raise("Failed to package #{platform} bundle: #{format_package_error(reason)}")
      end
    end)
  end

  defp read_project_defaults do
    project_config = Mix.Project.config()
    vitro_cfg = Keyword.get(project_config, :vitro, [])

    base =
      cond do
        Keyword.keyword?(vitro_cfg) -> Map.new(vitro_cfg)
        is_map(vitro_cfg) -> vitro_cfg
        true -> %{}
      end

    base
    |> maybe_remap_key(:app, :app_module)
    |> maybe_remap_key(:output, :output_dir)
    |> Map.put_new(:version, Keyword.get(project_config, :version))
  end

  defp maybe_remap_key(map, from_key, to_key) do
    case Map.pop(map, from_key) do
      {nil, rest} -> rest
      {val, rest} -> Map.put_new(rest, to_key, val)
    end
  end

  defp merge_package_cli_opts(defaults, cli_opts) do
    defaults
    |> maybe_put_cli(:name, Keyword.get(cli_opts, :name))
    |> maybe_put_cli(:app_module, parse_module(Keyword.get(cli_opts, :app)))
    |> maybe_put_cli(:output_dir, Keyword.get(cli_opts, :output))
    |> maybe_put_cli(:dry_run, Keyword.get(cli_opts, :dry_run))
    |> maybe_put_cli(:version, Keyword.get(cli_opts, :version))
    |> maybe_put_cli(:bundle_id, Keyword.get(cli_opts, :bundle_id))
    |> maybe_put_cli(:min_sdk, Keyword.get(cli_opts, :min_sdk))
  end

  defp maybe_put_cli(map, _key, nil), do: map
  defp maybe_put_cli(map, key, value), do: Map.put(map, key, value)

  defp parse_module(nil), do: nil

  defp parse_module(str) when is_binary(str) do
    trimmed = String.trim(str)

    if trimmed == "" do
      ""
    else
      trimmed
      |> String.trim_leading("Elixir.")
      |> String.split(".", trim: true)
      |> Module.concat()
    end
  end

  defp print_package_summary(result) do
    mode_label = if result.dry_run, do: " (dry-run)", else: ""
    Mix.shell().info("Vitro mobile package complete#{mode_label}:")
    Mix.shell().info("  Platform: #{result.platform}")
    Mix.shell().info("  Bundle: #{result.bundle_path}")
    Mix.shell().info("  Files (#{length(result.files)}):")

    Enum.each(result.files, fn file ->
      Mix.shell().info("    - #{file}")
    end)
  end

  defp format_package_error({:missing_required_field, :name}),
    do: "missing required :name (pass --name NAME or configure :vitro in mix.exs)"

  defp format_package_error({:missing_required_field, :app_module}),
    do: "missing required :app_module (pass --app MODULE or configure :vitro in mix.exs)"

  defp format_package_error({:unsupported_platform, platform}),
    do: "unsupported platform #{inspect(platform)} (expected :ios or :android)"

  defp format_package_error(reason), do: inspect(reason)

  defp query_xcrun_sdk(nil, _sdk), do: nil

  defp query_xcrun_sdk(xcrun, sdk) do
    case System.cmd(xcrun, ["--sdk", sdk, "--show-sdk-path"], stderr_to_stdout: true) do
      {out, 0} ->
        trimmed = String.trim(out)
        if trimmed != "" and File.dir?(trimmed), do: trimmed, else: nil

      {_out, _status} ->
        nil
    end
  rescue
    _ -> nil
  end

  defp find_android_ndk do
    env_candidates = [
      System.get_env("ANDROID_NDK_HOME"),
      System.get_env("ANDROID_NDK_ROOT"),
      System.get_env("NDK_HOME")
    ]

    direct =
      Enum.find(env_candidates, fn path ->
        is_binary(path) and path != "" and File.dir?(path)
      end)

    cond do
      direct != nil ->
        direct

      is_binary(System.get_env("ANDROID_HOME")) ->
        ndk_dir = Path.join(System.get_env("ANDROID_HOME"), "ndk")
        find_latest_ndk_subdir(ndk_dir)

      true ->
        nil
    end
  end

  defp find_latest_ndk_subdir(ndk_dir) do
    if File.dir?(ndk_dir) do
      case File.ls(ndk_dir) do
        {:ok, entries} ->
          entries
          |> Enum.sort(:desc)
          |> Enum.map(&Path.join(ndk_dir, &1))
          |> Enum.find(&File.dir?/1)

        _ ->
          nil
      end
    else
      nil
    end
  end

  defp report_ios(status) do
    Mix.shell().info("Vitro Mobile [iOS]:")

    Mix.shell().info(
      "  c_src/ios sources: #{if status.sources_present, do: "ok", else: "missing"}"
    )

    Mix.shell().info("  xcrun: #{status.xcrun || "not found"}")
    Mix.shell().info("  iphoneos SDK: #{status.iphoneos_sdk || "not found"}")
    Mix.shell().info("  iphonesimulator SDK: #{status.iphonesimulator_sdk || "not found"}")
    Mix.shell().info("  status: #{if status.ready, do: "ready", else: "toolchain unavailable"}")
  end

  defp report_android(status) do
    Mix.shell().info("Vitro Mobile [Android]:")

    Mix.shell().info(
      "  c_src/android sources: #{if status.sources_present, do: "ok", else: "missing"}"
    )

    Mix.shell().info("  ANDROID_NDK: #{status.ndk_path || "not found"}")
    Mix.shell().info("  ndk-build: #{status.ndk_build || "not found"}")
    Mix.shell().info("  status: #{if status.ready, do: "ready", else: "toolchain unavailable"}")
  end

  defp run_build(script_path, label) do
    unless File.regular?(script_path) do
      Mix.raise("Missing build script #{script_path}")
    end

    {_output, status} =
      System.cmd("bash", [script_path],
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    if status != 0 do
      Mix.raise("#{label} build failed (#{script_path} exited with #{status})")
    end
  end
end
