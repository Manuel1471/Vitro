defmodule Mix.Tasks.Vitro.Ios do
  @moduledoc """
  Builds (if needed), boots, installs, and runs a `Vitro.App` on the iOS Simulator
  via `Vitro.Driver.IOSSimulator` and `priv/VitroIOSHost.app`.

  ## Usage

      mix vitro.ios [examples/vitro_showcase.exs] [--device UUID_OR_NAME] [--port 47891]

  Options:

    * `--device` - Simulator device UUID or name (defaults to already-booted
      simulator or `"iPhone 17 Pro"`).
    * `--port` - Localhost TCP port for the iOS Simulator bridge (default `47891`).
  """

  use Mix.Task

  alias Vitro.Driver.IOSSimulator
  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache

  @shortdoc "Runs a Vitro application in the iOS Simulator"

  @default_app_path "examples/vitro_showcase.exs"
  @default_device "iPhone 17 Pro"
  @default_port 47891
  @bundle_id "dev.vitro.ios.host"
  @app_bundle_path "priv/VitroIOSHost.app"
  @ios_sim_build_script "c_src/ios/build_ios_sim.sh"
  @viewport {402.0, 874.0}

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} =
      OptionParser.parse(args,
        strict: [device: :string, port: :integer]
      )

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.ios: #{inspect(invalid)}")
    end

    app_arg =
      case positional do
        [] ->
          @default_app_path

        [arg] ->
          arg

        _ ->
          Mix.raise(
            "Expected at most one Vitro.App module or .exs path.\n" <>
              "Usage: mix vitro.ios [examples/vitro_showcase.exs] [--device UUID_OR_NAME] [--port 47891]"
          )
      end

    port = Keyword.get(opts, :port, @default_port)
    requested_device = Keyword.get(opts, :device)

    Mix.Task.run("app.start", [])
    ensure_nif_loaded!()
    ensure_ios_host_app!()

    {app_module, _watch_paths} = resolve_app_module!(app_arg)

    {:ok, text_cache} = Cache.start_link(measurer: NIF)

    caller = self()

    {:ok, driver} =
      IOSSimulator.start_link(
        port: port,
        text_cache: text_cache,
        on_connect: fn bound_port ->
          send(caller, {:ios_simulator_connected, bound_port})
        end
      )

    {:ok, runtime} =
      Runtime.start_link(
        app: app_module,
        app_opts: [viewport: @viewport],
        driver_mod: IOSSimulator,
        driver: driver,
        text_cache: text_cache,
        viewport: @viewport
      )

    :ok = IOSSimulator.subscribe(driver, self())
    runtime_ref = Process.monitor(runtime)

    try do
      Mix.shell().info(
        "Vitro iOS Simulator bridge listening on 127.0.0.1:#{port} for #{inspect(app_module)}"
      )

      boot_and_launch_simulator!(requested_device, port)
      Mix.shell().info("Waiting for iPhone Simulator (#{@bundle_id}) to connect...")
      wait_until_exit(runtime_ref, runtime)
    after
      if Process.alive?(runtime), do: GenServer.stop(runtime, :normal)
      if Process.alive?(driver), do: GenServer.stop(driver, :normal)
      if Process.alive?(text_cache), do: GenServer.stop(text_cache, :normal)
    end
  end

  defp ensure_nif_loaded! do
    nif_so = Path.join([File.cwd!(), "priv", "vitro_macos_nif.so"])

    if not File.exists?(nif_so) do
      Mix.Task.run("vitro.compile_native", [])
    end

    unless NIF.loaded?() do
      :ok = NIF.load_nif()
    end

    unless NIF.loaded?() do
      Mix.raise("Vitro macOS CoreText NIF failed to load")
    end
  end

  defp ensure_ios_host_app! do
    host_bin = Path.join(@app_bundle_path, "VitroIOSHost")

    unless File.dir?(@app_bundle_path) and File.regular?(host_bin) do
      unless File.regular?(@ios_sim_build_script) do
        Mix.raise("Missing iOS Simulator build script #{@ios_sim_build_script}")
      end

      Mix.shell().info("Building #{@app_bundle_path} via #{@ios_sim_build_script}...")

      {_out, status} =
        System.cmd("bash", [@ios_sim_build_script],
          into: IO.stream(:stdio, :line),
          stderr_to_stdout: true
        )

      if status != 0 do
        Mix.raise("Failed to build #{@app_bundle_path} (exit status #{status})")
      end
    end
  end

  defp boot_and_launch_simulator!(requested_device, port) do
    target = resolve_target_device(requested_device)

    Mix.shell().info("Booting iOS Simulator (#{target})...")
    boot_simulator!(target)

    {_out, _status} = System.cmd("open", ["-a", "Simulator"], stderr_to_stdout: true)

    Mix.shell().info("Installing #{@app_bundle_path}...")
    run_simctl!(["install", "booted", @app_bundle_path])

    Mix.shell().info("Launching #{@bundle_id}...")

    simctl_env = [{"SIMCTL_CHILD_VITRO_IOS_PORT", Integer.to_string(port)}]
    run_simctl!(["launch", "booted", @bundle_id], env: simctl_env)
  end

  defp resolve_target_device(device) when is_binary(device) and device != "", do: device

  defp resolve_target_device(nil) do
    case System.cmd("xcrun", ["simctl", "list", "devices", "booted"], stderr_to_stdout: true) do
      {out, 0} ->
        if String.contains?(out, "(Booted)") do
          "booted"
        else
          @default_device
        end

      _ ->
        @default_device
    end
  end

  defp boot_simulator!("booted") do
    run_simctl!(["bootstatus", "booted", "-b"])
  end

  defp boot_simulator!(device) do
    case System.cmd("xcrun", ["simctl", "boot", device], stderr_to_stdout: true) do
      {_out, 0} ->
        :ok

      {out, status} ->
        if String.contains?(out, "Unable to boot device in current state: Booted") do
          :ok
        else
          Mix.raise("xcrun simctl boot #{device} failed (#{status}): #{String.trim(out)}")
        end
    end

    run_simctl!(["bootstatus", device, "-b"])
  end

  defp run_simctl!(args, opts \\ []) do
    env = Keyword.get(opts, :env, [])

    case System.cmd("xcrun", ["simctl" | args], env: env, stderr_to_stdout: true) do
      {out, 0} ->
        out

      {out, status} ->
        Mix.raise("xcrun simctl #{Enum.join(args, " ")} failed (#{status}): #{String.trim(out)}")
    end
  end

  defp resolve_app_module!(app_arg) do
    if String.ends_with?(app_arg, ".exs") and File.regular?(app_arg) do
      compiled = Code.require_file(app_arg)
      modules = Enum.map(compiled, fn {mod, _bytecode} -> mod end)

      app_mod =
        Enum.find(modules, &vitro_app_module?/1) ||
          Mix.raise("No Vitro.App module found in #{app_arg}")

      {app_mod, [app_arg, "lib"]}
    else
      mod = Module.concat([app_arg])

      unless Code.ensure_loaded?(mod) do
        Mix.raise("Could not load Vitro.App module #{inspect(mod)}")
      end

      unless vitro_app_module?(mod) do
        Mix.raise("Module #{inspect(mod)} does not implement Vitro.App")
      end

      {mod, ["lib"]}
    end
  end

  defp vitro_app_module?(mod) do
    Code.ensure_loaded?(mod) and
      function_exported?(mod, :init, 1) and
      function_exported?(mod, :render, 1) and
      function_exported?(mod, :handle_event, 3)
  end

  defp wait_until_exit(runtime_ref, runtime) do
    receive do
      {:DOWN, ^runtime_ref, :process, ^runtime, _reason} ->
        :ok

      {:ios_simulator_connected, bound_port} ->
        Mix.shell().info("iPhone Simulator connected on 127.0.0.1:#{bound_port}!")
        wait_until_exit(runtime_ref, runtime)

      {:vitro_event, %Event{type: :window_close}} ->
        :ok

      {:vitro_event, _event} ->
        wait_until_exit(runtime_ref, runtime)
    end
  end
end
