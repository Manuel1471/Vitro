defmodule Vitro.Channel.Transport.Native do
  @moduledoc """
  Native `Vitro.Channel.Transport` backed by the C plugin registry
  (`Vitro.Driver.MacOS.NIF.invoke_plugin/3`).

  When the native NIF library is loaded, invocations are dispatched directly
  to `vitro_plugin_invoke` on the C plugin registry. When running headless
  (without the NIF loaded) or when a plugin is not registered in C
  (`VITRO_ERR_NOT_FOUND` / `-20`), the transport falls back to an optional
  `:fallback_handlers` map or replies with `{:error, :not_found}`.
  """

  use GenServer

  @behaviour Vitro.Channel.Transport

  alias Vitro.Channel.Codec
  alias Vitro.Driver.MacOS.NIF

  @vitro_err_not_found -20

  @typedoc "Fallback plugin handler function receiving `(method, decoded_args)`."
  @type handler_fun :: (String.t(), map() -> {:ok, term()} | :ok | {:error, term()})

  @type state :: %__MODULE__{
          fallback_handlers: %{optional(String.t()) => handler_fun()},
          subscribers: %{optional(pid()) => reference()},
          use_nif: boolean()
        }

  defstruct fallback_handlers: %{},
            subscribers: %{},
            use_nif: true

  ## Client API

  @doc """
  Starts a `Vitro.Channel.Transport.Native` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:fallback_handlers` - Optional `%{plugin => handler_fun}` map used when
      running headless (`NIF.loaded?() == false`) or when the C plugin registry
      reports `VITRO_ERR_NOT_FOUND`.
    * `:use_nif` - Whether to dispatch to `Vitro.Driver.MacOS.NIF.invoke_plugin/3`
      when the NIF is loaded (defaults to `true`).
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

  @impl Vitro.Channel.Transport
  @spec send_call(
          GenServer.server(),
          pos_integer(),
          String.t(),
          String.t(),
          binary()
        ) :: :ok | {:error, term()}
  def send_call(transport, call_id, plugin, method, payload_bin)
      when is_integer(call_id) and call_id > 0 and is_binary(plugin) and is_binary(method) and
             is_binary(payload_bin) do
    GenServer.call(transport, {:send_call, call_id, plugin, method, payload_bin})
  end

  @impl Vitro.Channel.Transport
  @spec subscribe(GenServer.server(), pid()) :: :ok
  def subscribe(transport, channel_pid) when is_pid(channel_pid) do
    GenServer.call(transport, {:subscribe, channel_pid})
  end

  @doc """
  Registers or replaces a fallback handler `fun` for `plugin`.

  The handler receives `(method, decoded_args)` and runs whenever the NIF is
  not loaded or `plugin` is not registered in the C plugin registry.
  """
  @spec register_fallback(GenServer.server(), String.t(), handler_fun()) :: :ok
  def register_fallback(transport, plugin, fun)
      when is_binary(plugin) and is_function(fun, 2) do
    GenServer.call(transport, {:register_fallback, plugin, fun})
  end

  @doc """
  Removes any fallback handler registered for `plugin`.
  """
  @spec unregister_fallback(GenServer.server(), String.t()) :: :ok
  def unregister_fallback(transport, plugin) when is_binary(plugin) do
    GenServer.call(transport, {:unregister_fallback, plugin})
  end

  @doc """
  Emits a native event to all subscribed `Vitro.Channel` processes.
  """
  @spec emit_event(GenServer.server(), String.t(), String.t(), term()) :: :ok
  def emit_event(transport, plugin, event_name, payload \\ %{})
      when is_binary(plugin) and is_binary(event_name) do
    GenServer.call(transport, {:emit_event, plugin, event_name, payload})
  end

  ## GenServer Callbacks

  @impl GenServer
  def init(opts) do
    fallback_handlers = Keyword.get(opts, :fallback_handlers, %{})
    use_nif = Keyword.get(opts, :use_nif, true)

    unless is_map(fallback_handlers) do
      raise ArgumentError,
            "invalid :fallback_handlers option: #{inspect(fallback_handlers)}"
    end

    unless is_boolean(use_nif) do
      raise ArgumentError, "invalid :use_nif option: #{inspect(use_nif)}"
    end

    {:ok, %__MODULE__{fallback_handlers: fallback_handlers, use_nif: use_nif}}
  end

  @impl GenServer
  def handle_call({:register_fallback, plugin, fun}, _from, state) do
    {:reply, :ok, %{state | fallback_handlers: Map.put(state.fallback_handlers, plugin, fun)}}
  end

  def handle_call({:unregister_fallback, plugin}, _from, state) do
    {:reply, :ok, %{state | fallback_handlers: Map.delete(state.fallback_handlers, plugin)}}
  end

  def handle_call({:subscribe, channel_pid}, _from, state) do
    if Map.has_key?(state.subscribers, channel_pid) do
      {:reply, :ok, state}
    else
      ref = Process.monitor(channel_pid)
      {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, channel_pid, ref)}}
    end
  end

  def handle_call({:emit_event, plugin, event_name, payload}, _from, state) do
    msg = {:vitro_channel_event, plugin, event_name, payload}

    Enum.each(state.subscribers, fn {pid, _ref} ->
      send(pid, msg)
    end)

    {:reply, :ok, state}
  end

  def handle_call({:send_call, call_id, plugin, method, payload_bin}, _from, state) do
    subscribers = Map.keys(state.subscribers)
    fallback = Map.get(state.fallback_handlers, plugin)
    use_nif = state.use_nif

    spawn(fn ->
      msg = dispatch_call(use_nif, fallback, call_id, plugin, method, payload_bin)
      broadcast(subscribers, msg)
    end)

    {:reply, :ok, state}
  end

  @impl GenServer
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}
  end

  def handle_info(_other, state) do
    {:noreply, state}
  end

  ## Internal Helpers

  defp dispatch_call(true, fallback, call_id, plugin, method, payload_bin) do
    if NIF.loaded?() do
      case NIF.invoke_plugin(plugin, method, payload_bin) do
        {:ok, out_bin} ->
          encode_native_reply(call_id, out_bin)

        {:error, :nif_not_loaded} ->
          run_fallback_or_not_found(fallback, call_id, method, payload_bin)

        {:error, @vitro_err_not_found} ->
          run_fallback_or_not_found(fallback, call_id, method, payload_bin)

        {:error, rc} ->
          {:vitro_channel_error, call_id, {:native_error, rc}}
      end
    else
      run_fallback_or_not_found(fallback, call_id, method, payload_bin)
    end
  end

  defp dispatch_call(false, fallback, call_id, _plugin, method, payload_bin) do
    run_fallback_or_not_found(fallback, call_id, method, payload_bin)
  end

  defp encode_native_reply(call_id, <<>>) do
    encode_reply(call_id, nil)
  end

  defp encode_native_reply(call_id, <<"VTC", 1::8, _rest::binary>> = framed) do
    case Codec.decode(framed) do
      {:ok, _decoded} -> {:vitro_channel_reply, call_id, framed}
      {:error, _reason} -> encode_raw_output(call_id, framed)
    end
  end

  defp encode_native_reply(call_id, out_bin) when is_binary(out_bin) do
    encode_raw_output(call_id, out_bin)
  end

  defp encode_raw_output(call_id, out_bin) do
    if String.valid?(out_bin) do
      encode_reply(call_id, out_bin)
    else
      encode_reply(call_id, {:bytes, out_bin})
    end
  end

  defp run_fallback_or_not_found(nil, call_id, _method, _payload_bin) do
    {:vitro_channel_error, call_id, :not_found}
  end

  defp run_fallback_or_not_found(handler, call_id, method, payload_bin) do
    case Codec.decode(payload_bin) do
      {:ok, args} ->
        invoke_fallback_handler(handler, call_id, method, args)

      {:error, reason} ->
        {:vitro_channel_error, call_id, {:decode_error, reason}}
    end
  end

  defp invoke_fallback_handler(handler, call_id, method, args) do
    case handler.(method, args) do
      :ok ->
        encode_reply(call_id, nil)

      {:ok, result} ->
        encode_reply(call_id, result)

      {:error, reason} ->
        {:vitro_channel_error, call_id, reason}

      other ->
        {:vitro_channel_error, call_id, {:invalid_handler_return, other}}
    end
  rescue
    exception ->
      {:vitro_channel_error, call_id, {:handler_exception, Exception.message(exception)}}
  end

  defp encode_reply(call_id, result) do
    case Codec.encode(result) do
      {:ok, reply_bin} -> {:vitro_channel_reply, call_id, reply_bin}
      {:error, reason} -> {:vitro_channel_error, call_id, {:encode_error, reason}}
    end
  end

  defp broadcast(subscribers, msg) do
    Enum.each(subscribers, fn pid -> send(pid, msg) end)
  end
end
