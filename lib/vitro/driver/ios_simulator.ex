defmodule Vitro.Driver.IOSSimulator do
  @moduledoc """
  TCP bridge driver implementing `Vitro.Driver` for the iOS Simulator host app
  (`priv/VitroIOSHost.app`).

  Listens on `127.0.0.1` (default port `47891`) with 4-byte Big-Endian packet
  framing (`{:packet, 4}`). Mutation batches applied before the Simulator connects
  are buffered in order in `applied_batches` and replayed immediately upon
  connection so the Simulator screen renders instantaneously on launch.

  Text layout queries are measured in-process via `Vitro.Driver.MacOS.NIF`
  (CoreText) and optional `Vitro.TextMetrics.Cache`.
  """

  use GenServer

  require Logger

  @behaviour Vitro.Driver

  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache

  @default_port 47891

  @type state :: %__MODULE__{
          listen_socket: :gen_tcp.socket() | nil,
          socket: :gen_tcp.socket() | nil,
          port: :inet.port_number(),
          acceptor_pid: pid() | nil,
          applied_batches: [binary()],
          text_cache: GenServer.server() | nil,
          subscribers: %{optional(pid()) => reference()},
          on_connect: (-> any()) | (:inet.port_number() -> any()) | nil
        }

  defstruct listen_socket: nil,
            socket: nil,
            port: @default_port,
            acceptor_pid: nil,
            applied_batches: [],
            text_cache: nil,
            subscribers: %{},
            on_connect: nil

  ## Client API

  @doc """
  Starts a `Vitro.Driver.IOSSimulator` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:port` - Localhost TCP port to listen on (defaults to `47891`; `0` for ephemeral).
    * `:text_cache` - Optional `Vitro.TextMetrics.Cache` server.
    * `:on_connect` - Optional 0-arity or 1-arity callback invoked when a Simulator connects.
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
  def apply_batch(driver, batch_iodata) do
    with {:ok, binary} <- to_binary(batch_iodata) do
      GenServer.call(driver, {:apply_batch, binary})
    end
  end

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
  Returns the TCP port the driver is listening on.
  """
  @spec port(GenServer.server()) :: :inet.port_number()
  def port(driver) do
    GenServer.call(driver, :port)
  end

  @doc """
  Returns `true` if an iOS Simulator socket is currently connected.
  """
  @spec connected?(GenServer.server()) :: boolean()
  def connected?(driver) do
    GenServer.call(driver, :connected?)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    requested_port = Keyword.get(opts, :port, @default_port)
    text_cache = Keyword.get(opts, :text_cache, nil)
    on_connect = Keyword.get(opts, :on_connect, nil)

    listen_opts = [
      :binary,
      {:packet, 4},
      {:active, true},
      {:reuseaddr, true},
      {:ip, {127, 0, 0, 1}}
    ]

    case :gen_tcp.listen(requested_port, listen_opts) do
      {:ok, listen_socket} ->
        {:ok, actual_port} = :inet.port(listen_socket)
        parent = self()
        acceptor_pid = spawn_link(fn -> accept_loop(listen_socket, parent) end)

        {:ok,
         %__MODULE__{
           listen_socket: listen_socket,
           port: actual_port,
           acceptor_pid: acceptor_pid,
           text_cache: text_cache,
           on_connect: on_connect
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl GenServer
  def handle_call({:apply_batch, binary}, _from, state) do
    applied_batches = state.applied_batches ++ [binary]

    next_state =
      case state.socket do
        nil ->
          %{state | applied_batches: applied_batches}

        socket ->
          case :gen_tcp.send(socket, binary) do
            :ok ->
              %{state | applied_batches: applied_batches}

            {:error, reason} ->
              Logger.warning(
                "Vitro.Driver.IOSSimulator send failed (#{inspect(reason)}); buffering for reconnect"
              )

              safe_close(socket)
              %{state | socket: nil, applied_batches: applied_batches}
          end
      end

    {:reply, :ok, next_state}
  end

  def handle_call({:measure_text, queries}, _from, state) do
    reply =
      case state.text_cache do
        nil ->
          if NIF.loaded?() do
            {:ok, NIF.measure_batch(queries)}
          else
            {:error, :nif_not_loaded}
          end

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

  def handle_call(:port, _from, state) do
    {:reply, state.port, state}
  end

  def handle_call(:connected?, _from, state) do
    {:reply, state.socket != nil, state}
  end

  @impl GenServer
  def handle_info({:sim_connected, client_socket}, state) do
    if state.socket != nil and state.socket != client_socket do
      safe_close(state.socket)
    end

    Logger.info(
      "iPhone Simulator connected on 127.0.0.1:#{state.port} " <>
        "(replaying #{length(state.applied_batches)} batch(es))"
    )

    invoke_on_connect(state.on_connect, state.port)

    next_socket =
      case replay_batches(client_socket, state.applied_batches) do
        :ok ->
          client_socket

        {:error, reason} ->
          Logger.warning("Vitro.Driver.IOSSimulator replay failed: #{inspect(reason)}")
          safe_close(client_socket)
          nil
      end

    {:noreply, %{state | socket: next_socket}}
  end

  def handle_info({:tcp, socket, bin}, %{socket: socket} = state) do
    case Event.decode(bin) do
      {:ok, event} ->
        msg = {:vitro_event, event}

        Enum.each(state.subscribers, fn {pid, _ref} ->
          send(pid, msg)
        end)

      {:error, reason} ->
        Logger.warning("Vitro.Driver.IOSSimulator failed to decode event: #{inspect(reason)}")
    end

    {:noreply, state}
  end

  def handle_info({:tcp_closed, socket}, %{socket: socket} = state) do
    Logger.info("iPhone Simulator disconnected from 127.0.0.1:#{state.port}")
    safe_close(socket)
    {:noreply, %{state | socket: nil}}
  end

  def handle_info({:tcp_error, socket, reason}, %{socket: socket} = state) do
    Logger.warning("Vitro.Driver.IOSSimulator socket error: #{inspect(reason)}")
    safe_close(socket)
    {:noreply, %{state | socket: nil}}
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
  def terminate(_reason, state) do
    safe_close(state.socket)
    safe_close(state.listen_socket)
    :ok
  end

  ## Private Helpers

  defp accept_loop(listen_socket, parent) do
    case :gen_tcp.accept(listen_socket) do
      {:ok, client_socket} ->
        case :gen_tcp.controlling_process(client_socket, parent) do
          :ok ->
            send(parent, {:sim_connected, client_socket})

          {:error, _reason} ->
            safe_close(client_socket)
        end

        accept_loop(listen_socket, parent)

      {:error, :closed} ->
        :ok

      {:error, _reason} ->
        accept_loop(listen_socket, parent)
    end
  end

  defp replay_batches(_socket, []), do: :ok

  defp replay_batches(socket, [batch | rest]) do
    case :gen_tcp.send(socket, batch) do
      :ok -> replay_batches(socket, rest)
      {:error, _reason} = error -> error
    end
  end

  defp safe_close(nil), do: :ok

  defp safe_close(socket) do
    :gen_tcp.close(socket)
    :ok
  catch
    :error, _ -> :ok
  end

  defp invoke_on_connect(nil, _port), do: :ok
  defp invoke_on_connect(fun, _port) when is_function(fun, 0), do: fun.()
  defp invoke_on_connect(fun, port) when is_function(fun, 1), do: fun.(port)

  defp to_binary(binary) when is_binary(binary), do: {:ok, binary}

  defp to_binary(iodata) when is_list(iodata) do
    {:ok, IO.iodata_to_binary(iodata)}
  rescue
    ArgumentError -> {:error, :invalid_iodata}
  end

  defp to_binary(_other), do: {:error, :invalid_iodata}
end
