defmodule Vitro.Driver.Windows do
  @moduledoc """
  Native Windows Win32 / Direct2D / DirectWrite driver implementing `Vitro.Driver`.

  Communicates with the out-of-process `priv/vitro_windows_host.exe` executable over
  an Erlang `Port` framed with 4-byte Big-Endian packet lengths (`{:packet, 4}`),
  and evaluates text layout queries via `Vitro.TextMetrics.Cache` or the
  configured measurer (falling back to `Vitro.TextMetrics.MonospaceMeasurer`
  when not running on Windows).

  Set `launch_host: false` in `start_link/1` for headless testing of text
  measurement and subscriber management without spawning the Win32 host.
  """

  use GenServer

  require Logger

  @behaviour Vitro.Driver

  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer

  @type state :: %__MODULE__{
          port: port() | nil,
          host_path: String.t(),
          launch_host: boolean(),
          app_name: String.t() | nil,
          app_icon: String.t() | nil,
          text_cache: GenServer.server() | nil,
          measurer: module(),
          subscribers: %{optional(pid()) => reference()}
        }

  defstruct port: nil,
            host_path: nil,
            launch_host: true,
            app_name: nil,
            app_icon: nil,
            text_cache: nil,
            measurer: MonospaceMeasurer,
            subscribers: %{}

  ## Client API

  @doc """
  Starts a `Vitro.Driver.Windows` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:host_path` - Path to `vitro_windows_host.exe` executable
      (defaults to `priv/vitro_windows_host.exe`).
    * `:text_cache` - Optional `Vitro.TextMetrics.Cache` server.
    * `:measurer` - Module implementing `Vitro.TextMetrics.Measurer`
      (defaults to `Vitro.TextMetrics.MonospaceMeasurer`).
    * `:launch_host` - Whether to spawn `vitro_windows_host.exe` on startup
      (defaults to `true`).
    * `:app_name` - Optional application name forwarded as `--name` CLI arg.
    * `:app_icon` - Optional icon spec/path forwarded as `--icon` CLI arg.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.pop(opts, :name) do
        {nil, rest} -> {[], rest}
        {name, rest} -> {[name: name], rest}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @impl Vitro.Driver
  @spec apply_batch(GenServer.server(), iodata()) :: :ok | {:error, term()}
  def apply_batch(driver, batch_iodata)
      when is_binary(batch_iodata) or is_list(batch_iodata) do
    GenServer.call(driver, {:apply_batch, batch_iodata})
  end

  def apply_batch(_driver, _invalid), do: {:error, :invalid_iodata}

  @impl Vitro.Driver
  @spec measure_text(GenServer.server(), [Vitro.TextMetrics.Query.t()]) ::
          {:ok, [Vitro.TextMetrics.Result.t()]} | {:error, term()}
  def measure_text(driver, queries) when is_list(queries) do
    GenServer.call(driver, {:measure_text, queries})
  end

  @impl Vitro.Driver
  @spec subscribe(GenServer.server(), pid()) :: :ok
  def subscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:subscribe, pid})
  end

  @doc """
  Unsubscribes `pid` from receiving `{:vitro_event, event}` messages.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:unsubscribe, pid})
  end

  @doc """
  Returns the default path to the `vitro_windows_host.exe` native executable.
  """
  @spec default_host_path() :: String.t()
  def default_host_path do
    priv_candidate =
      case :code.priv_dir(:vitro) do
        {:error, :bad_name} -> Path.expand("../../../../priv", __DIR__)
        dir -> List.to_string(dir)
      end

    primary = Path.join(priv_candidate, "vitro_windows_host.exe")

    if File.exists?(primary) do
      primary
    else
      fallback = Path.expand("../../../../priv/vitro_windows_host.exe", __DIR__)
      if File.exists?(fallback), do: fallback, else: primary
    end
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    host_path = Keyword.get_lazy(opts, :host_path, &default_host_path/0)
    launch_host = Keyword.get(opts, :launch_host, true)
    app_name = Keyword.get(opts, :app_name, nil)
    app_icon = Keyword.get(opts, :app_icon, nil)
    text_cache = Keyword.get(opts, :text_cache, nil)
    measurer = Keyword.get(opts, :measurer, default_measurer())
    cli_args = build_cli_args(app_name, app_icon)

    case maybe_open_host(launch_host, host_path, cli_args) do
      {:ok, port} ->
        {:ok,
         %__MODULE__{
           port: port,
           host_path: host_path,
           launch_host: launch_host,
           app_name: app_name,
           app_icon: app_icon,
           text_cache: text_cache,
           measurer: measurer
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:apply_batch, _batch_iodata}, _from, %{port: nil} = state) do
    {:reply, {:error, :host_not_running}, state}
  end

  def handle_call({:apply_batch, batch_iodata}, _from, %{port: port} = state) do
    # Pass iodata directly to Port.command/2 so the BEAM writes scatter-gather
    # iovecs over the {:packet, 4} port without flattening binaries in Elixir.
    try do
      true = Port.command(port, batch_iodata)
      {:reply, :ok, state}
    rescue
      ArgumentError ->
        if Port.info(port) == nil do
          {:reply, {:error, :host_not_running}, %{state | port: nil}}
        else
          {:reply, {:error, :invalid_iodata}, state}
        end
    end
  end

  def handle_call({:measure_text, queries}, _from, state) do
    reply =
      case state.text_cache do
        nil ->
          {:ok, state.measurer.measure_batch(queries)}

        cache ->
          {:ok, Cache.measure_batch(cache, queries)}
      end

    {:reply, reply, state}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    if Map.has_key?(state.subscribers, pid) do
      {:reply, :ok, state}
    else
      ref = Process.monitor(pid)
      {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, pid, ref)}}
    end
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    case Map.pop(state.subscribers, pid) do
      {nil, _subscribers} ->
        {:reply, :ok, state}

      {ref, subscribers} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{state | subscribers: subscribers}}
    end
  end

  @impl GenServer
  def handle_info({port, {:data, bin}}, %{port: port} = state) do
    case Event.decode(bin) do
      {:ok, event} ->
        msg = {:vitro_event, event}

        Enum.each(state.subscribers, fn {pid, _ref} ->
          send(pid, msg)
        end)

      {:error, reason} ->
        Logger.warning("Vitro.Driver.Windows failed to decode event: #{inspect(reason)}")
    end

    {:noreply, state}
  end

  def handle_info({port, {:exit_status, status}}, %{port: port} = state) do
    if status != 0 do
      Logger.warning("Vitro Windows host exited with status #{status}")
    end

    {:noreply, %{state | port: nil}}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.subscribers, pid) do
      ^ref ->
        {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}

      _other ->
        {:noreply, state}
    end
  end

  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl GenServer
  def terminate(_reason, %{port: port}) when is_port(port) do
    if Port.info(port) != nil do
      Port.close(port)
    end

    :ok
  catch
    :error, _ -> :ok
  end

  def terminate(_reason, _state), do: :ok

  ## Private Helpers

  defp default_measurer do
    MonospaceMeasurer
  end

  defp maybe_open_host(false, _host_path, _cli_args), do: {:ok, nil}

  defp maybe_open_host(true, host_path, cli_args) do
    if File.regular?(host_path) do
      # {:packet, 4} frames both outbound batches and inbound events with a
      # 4-byte Big-Endian length header matching the native host wire protocol.
      base_opts = [:binary, {:packet, 4}, :exit_status]
      port_opts = if cli_args == [], do: base_opts, else: base_opts ++ [args: cli_args]

      port = Port.open({:spawn_executable, host_path}, port_opts)

      {:ok, port}
    else
      {:error, {:host_not_found, host_path}}
    end
  end

  defp build_cli_args(app_name, app_icon) do
    []
    |> maybe_append_cli_arg("--name", app_name)
    |> maybe_append_cli_arg("--icon", app_icon)
  end

  defp maybe_append_cli_arg(args, flag, value) when is_binary(value) and value != "" do
    args ++ [flag, value]
  end

  defp maybe_append_cli_arg(args, _flag, _value), do: args
end
