defmodule Mix.Tasks.Vitro.Mobile do
  @moduledoc """
  Checks mobile toolchain availability (Xcode/iOS SDK and Android NDK) or
  invokes mobile native library build scripts.

  ## Usage

      mix vitro.mobile --ios --check
      mix vitro.mobile --android --check
      mix vitro.mobile --ios --android --check
      mix vitro.mobile --ios --build
      mix vitro.mobile --android --build
  """

  use Mix.Task

  @shortdoc "Checks iOS/Android toolchain readiness and builds mobile native libraries"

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

  @impl Mix.Task
  def run(args) do
    {opts, _rest, _invalid} =
      OptionParser.parse(args,
        switches: [ios: :boolean, android: :boolean, check: :boolean, build: :boolean]
      )

    ios? = Keyword.get(opts, :ios, false)
    android? = Keyword.get(opts, :android, false)
    check? = Keyword.get(opts, :check, false)
    build? = Keyword.get(opts, :build, false)

    check_ios? = ios? || (!ios? and !android?)
    check_android? = android? || (!ios? and !android?)

    if build? and not check? do
      if check_ios?, do: run_build("c_src/ios/build_ios.sh", "iOS")
      if check_android?, do: run_build("c_src/android/build_android.sh", "Android")
    else
      if check_ios? do
        report_ios(check_ios())
      end

      if check_android? do
        report_android(check_android())
      end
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
