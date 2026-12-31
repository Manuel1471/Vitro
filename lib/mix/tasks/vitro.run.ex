defmodule Mix.Tasks.Vitro.Run do
  @moduledoc """
  Runs a `Vitro.App` module on the native macOS AppKit driver.

  ## Usage

      mix vitro.run AppModule [--hot-reload] [--width 800] [--height 600] [--name "My App"] [--icon IconSpec]

  You can also pass a `.exs` script path (such as `examples/counter_app.exs`)
  defining a `Vitro.App` module.
  """

  use Mix.Task

  alias Vitro.Driver.MacOS
  alias Vitro.Driver.MacOS.NIF
  alias Vitro.HotReload
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache

  @shortdoc "Runs a Vitro application on the macOS native driver"

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} =
      OptionParser.parse(args,
        strict: [
          hot_reload: :boolean,
          width: :integer,
          height: :integer,
          name: :string,
          icon: :string
        ]
      )

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.run: #{inspect(invalid)}")
    end

    app_arg =
      case positional do
        [arg] ->
          arg

        _ ->
          Mix.raise(
            "Expected a Vitro.App module or .exs path.\nUsage: mix vitro.run AppModule [--hot-reload] [--width 800] [--height 600] [--name \"My App\"] [--icon IconSpec]"
          )
      end

    Mix.Task.run("app.start", [])
    ensure_native_artifacts!()

    {app_module, watch_paths} = resolve_app_module!(app_arg)

    width = Keyword.get(opts, :width, 800) * 1.0
    height = Keyword.get(opts, :height, 600) * 1.0
    hot_reload? = Keyword.get(opts, :hot_reload, false)
    app_name = opts[:name]
    app_icon = opts[:icon]

    {:ok, text_cache} = Cache.start_link(measurer: NIF)

    {:ok, driver} =
      MacOS.start_link(
        text_cache: text_cache,
        app_name: app_name,
        app_icon: app_icon
      )

    {:ok, runtime} =
      Runtime.start_link(
        app: app_module,
        app_opts: [app_name: app_name, app_icon: app_icon],
        driver_mod: MacOS,
        driver: driver,
        text_cache: text_cache,
        viewport: {width, height}
      )

    :ok = MacOS.subscribe(driver, self())

    hot_reload_pid =
      if hot_reload? do
        {:ok, hr} = HotReload.start_link(paths: watch_paths, runtime: runtime)
        hr
      else
        nil
      end

    runtime_ref = Process.monitor(runtime)

    try do
      wait_until_closed(runtime_ref, runtime)
    after
      if is_pid(hot_reload_pid) and Process.alive?(hot_reload_pid),
        do: GenServer.stop(hot_reload_pid, :normal)

      if Process.alive?(runtime), do: GenServer.stop(runtime, :normal)
      if Process.alive?(driver), do: GenServer.stop(driver, :normal)
      if Process.alive?(text_cache), do: GenServer.stop(text_cache, :normal)
    end
  end

  defp ensure_native_artifacts! do
    nif_so = Path.join([File.cwd!(), "priv", "vitro_macos_nif.so"])
    host_bin = MacOS.default_host_path()

    if not File.exists?(nif_so) or not File.regular?(host_bin) do
      Mix.Task.run("vitro.compile_native", [])
    end

    unless NIF.loaded?() do
      :ok = NIF.load_nif()
    end

    unless NIF.loaded?() do
      Mix.raise("Vitro macOS NIF failed to load after compilation")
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

  defp wait_until_closed(runtime_ref, runtime) do
    receive do
      {:DOWN, ^runtime_ref, :process, ^runtime, _reason} ->
        :ok

      {:vitro_event, %Event{type: :window_close}} ->
        :ok
    end
  end
end
