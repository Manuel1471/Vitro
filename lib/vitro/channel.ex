defmodule Vitro.Channel do
  @moduledoc """
  Bidirectional native plugin channel for Vitro.

  `Vitro.Channel` routes method invocations from Elixir plugins to either
  in-process Elixir handlers (`register_handler/3`) or an underlying
  `Vitro.Channel.Transport` (such as `Vitro.Channel.Transport.Memory` in tests
  or a native C/Swift/Kotlin bridge in production).

  It provides:

    * Big-Endian binary payload encoding and decoding via `Vitro.Channel.Codec`
      with strict size and depth bounds.
    * Monotonic `call_id` request/response correlation with per-call timeouts.
    * Native event streams (`subscribe/4`) with automatic `Process.monitor/1`
      cleanup when subscriber processes exit (`:DOWN`), delivering
      `{:vitro_channel_event, plugin, event_name, payload}`.
  """

  use GenServer

  defmodule Codec do
    @moduledoc """
    Zero-dependency Big-Endian binary encoder and decoder for plugin payloads.

    Wire format (`v1`):

      * 4-byte frame header: `<<"VTC", 1::8>>`
      * Tagged recursive value:
        * `0x00` - `nil`
        * `0x01` - boolean (`0` = `false`, `1` = `true`)
        * `0x02` - signed 64-bit Big-Endian integer (`int64`)
        * `0x03` - IEEE 754 64-bit Big-Endian float (`float64`)
        * `0x04` - UTF-8 string (`len::32-big, utf8_bytes::binary-size(len)`)
        * `0x05` - raw binary (`{:bytes, bin}`: `len::32-big, bin::binary-size(len)`)
        * `0x06` - list (`count::32-big, elem_1, ..., elem_n`)
        * `0x07` - string-keyed map (`count::32-big, key_len::32-big, key, val, ...`)

    All lengths, collection counts, nesting depth, and total payload sizes are
    bounded, and malformed inputs always return `{:error, reason}` without raising.
    """

    @magic "VTC"
    @version 1

    @tag_nil 0x00
    @tag_bool 0x01
    @tag_int64 0x02
    @tag_float64 0x03
    @tag_string 0x04
    @tag_bytes 0x05
    @tag_list 0x06
    @tag_map 0x07

    @min_i64 -0x8000000000000000
    @max_i64 0x7FFFFFFFFFFFFFFF

    @max_string_bytes 16 * 1024 * 1024
    @max_binary_bytes 16 * 1024 * 1024
    @max_collection_length 65_536
    @max_payload_bytes 32 * 1024 * 1024
    @max_depth 64

    @typedoc "Raw binary wrapper distinguishing raw byte buffers from UTF-8 strings."
    @type bytes_wrapper :: {:bytes, binary()}

    @typedoc "Value supported by `Vitro.Channel.Codec`."
    @type encodable ::
            nil
            | boolean()
            | integer()
            | float()
            | String.t()
            | bytes_wrapper()
            | [encodable()]
            | %{optional(String.t()) => encodable()}

    @doc """
    Returns the maximum allowed nesting depth for lists and maps (`#{@max_depth}`).
    """
    @spec max_depth() :: pos_integer()
    def max_depth, do: @max_depth

    @doc """
    Returns the maximum number of items allowed in a single list or map
    (`#{@max_collection_length}`).
    """
    @spec max_collection_length() :: pos_integer()
    def max_collection_length, do: @max_collection_length

    @doc """
    Returns the maximum byte length allowed for a UTF-8 string (`#{@max_string_bytes}`).
    """
    @spec max_string_bytes() :: pos_integer()
    def max_string_bytes, do: @max_string_bytes

    @doc """
    Returns the maximum byte length allowed for a `{:bytes, binary()}` value
    (`#{@max_binary_bytes}`).
    """
    @spec max_binary_bytes() :: pos_integer()
    def max_binary_bytes, do: @max_binary_bytes

    @doc """
    Returns the maximum encoded frame size in bytes (`#{@max_payload_bytes}`).
    """
    @spec max_payload_bytes() :: pos_integer()
    def max_payload_bytes, do: @max_payload_bytes

    @doc """
    Encodes a supported Elixir value into a framed Big-Endian binary.
    """
    @spec encode(term()) :: {:ok, binary()} | {:error, term()}
    def encode(value) do
      case encode_value(value, 0) do
        {:ok, iodata} ->
          bin = IO.iodata_to_binary([<<@magic, @version::8>> | iodata])

          if byte_size(bin) <= @max_payload_bytes do
            {:ok, bin}
          else
            {:error, {:payload_too_large, byte_size(bin)}}
          end

        {:error, _reason} = error ->
          error
      end
    end

    @doc """
    Encodes a supported Elixir value into a framed Big-Endian binary, raising
    `ArgumentError` on invalid input.
    """
    @spec encode!(term()) :: binary()
    def encode!(value) do
      case encode(value) do
        {:ok, bin} ->
          bin

        {:error, reason} ->
          raise ArgumentError, "failed to encode channel payload: #{inspect(reason)}"
      end
    end

    @doc """
    Decodes a framed Big-Endian binary produced by `encode/1`.

    Rejects truncated frames, unknown tags, non-UTF-8 strings, oversized
    collections, excessive nesting, and trailing bytes.
    """
    @spec decode(term()) :: {:ok, encodable()} | {:error, term()}
    def decode(bin) when is_binary(bin) and byte_size(bin) > @max_payload_bytes do
      {:error, {:payload_too_large, byte_size(bin)}}
    end

    def decode(<<@magic, @version::8, payload::binary>>) do
      case decode_value(payload, 0) do
        {:ok, value, <<>>} -> {:ok, value}
        {:ok, _value, rest} -> {:error, {:trailing_bytes, byte_size(rest)}}
        {:error, _reason} = error -> error
      end
    end

    def decode(<<@magic, version::8, _payload::binary>>) do
      {:error, {:unsupported_version, version}}
    end

    def decode(<<a::8, b::8, c::8, _rest::binary>>)
        when a != ?V or b != ?T or c != ?C do
      {:error, :invalid_magic}
    end

    def decode(bin) when is_binary(bin) do
      {:error, :truncated}
    end

    def decode(_other) do
      {:error, :invalid_binary}
    end

    @doc """
    Decodes a framed Big-Endian binary, raising `ArgumentError` on malformed input.
    """
    @spec decode!(term()) :: encodable()
    def decode!(bin) do
      case decode(bin) do
        {:ok, value} ->
          value

        {:error, reason} ->
          raise ArgumentError, "failed to decode channel payload: #{inspect(reason)}"
      end
    end

    ## Encoding helpers

    defp encode_value(nil, _depth), do: {:ok, <<@tag_nil>>}
    defp encode_value(false, _depth), do: {:ok, <<@tag_bool, 0>>}
    defp encode_value(true, _depth), do: {:ok, <<@tag_bool, 1>>}

    defp encode_value(val, _depth)
         when is_integer(val) and val >= @min_i64 and val <= @max_i64 do
      {:ok, <<@tag_int64, val::signed-big-64>>}
    end

    defp encode_value(val, _depth) when is_integer(val) do
      {:error, {:integer_out_of_range, val}}
    end

    defp encode_value(val, _depth) when is_float(val) do
      {:ok, <<@tag_float64, val::float-big-64>>}
    end

    defp encode_value(val, _depth) when is_binary(val) do
      cond do
        byte_size(val) > @max_string_bytes ->
          {:error, {:string_too_large, byte_size(val)}}

        not String.valid?(val) ->
          {:error, :invalid_utf8}

        true ->
          {:ok, [<<@tag_string, byte_size(val)::big-32>>, val]}
      end
    end

    defp encode_value({:bytes, bin}, _depth) when is_binary(bin) do
      if byte_size(bin) > @max_binary_bytes do
        {:error, {:binary_too_large, byte_size(bin)}}
      else
        {:ok, [<<@tag_bytes, byte_size(bin)::big-32>>, bin]}
      end
    end

    defp encode_value(list, depth) when is_list(list) do
      if depth >= @max_depth do
        {:error, :max_depth_exceeded}
      else
        encode_list(list, depth + 1, 0, [])
      end
    end

    defp encode_value(map, depth) when is_map(map) and not is_struct(map) do
      cond do
        depth >= @max_depth ->
          {:error, :max_depth_exceeded}

        map_size(map) > @max_collection_length ->
          {:error, {:collection_too_large, map_size(map)}}

        true ->
          entries =
            map
            |> Map.to_list()
            |> Enum.sort_by(fn {k, _v} -> k end)

          encode_map_entries(entries, depth + 1, map_size(map), [])
      end
    end

    defp encode_value(other, _depth) do
      {:error, {:unsupported_value, other}}
    end

    defp encode_list([], _depth, count, acc) do
      {:ok, [<<@tag_list, count::big-32>> | :lists.reverse(acc)]}
    end

    defp encode_list(_list, _depth, count, _acc) when count >= @max_collection_length do
      {:error, {:collection_too_large, count + 1}}
    end

    defp encode_list([head | tail], depth, count, acc) when is_list(tail) do
      case encode_value(head, depth) do
        {:ok, encoded} -> encode_list(tail, depth, count + 1, [encoded | acc])
        {:error, _reason} = error -> error
      end
    end

    defp encode_list([_head | improper_tail], _depth, _count, _acc) do
      {:error, {:improper_list, improper_tail}}
    end

    defp encode_map_entries([], _depth, count, acc) do
      {:ok, [<<@tag_map, count::big-32>> | :lists.reverse(acc)]}
    end

    defp encode_map_entries([{key, val} | rest], depth, count, acc) do
      with :ok <- validate_map_key(key),
           {:ok, encoded_val} <- encode_value(val, depth) do
        entry = [<<byte_size(key)::big-32>>, key, encoded_val]
        encode_map_entries(rest, depth, count, [entry | acc])
      end
    end

    defp validate_map_key(key) when is_binary(key) do
      cond do
        byte_size(key) > @max_string_bytes -> {:error, {:string_too_large, byte_size(key)}}
        not String.valid?(key) -> {:error, :invalid_utf8}
        true -> :ok
      end
    end

    defp validate_map_key(other), do: {:error, {:invalid_map_key, other}}

    ## Decoding helpers

    defp decode_value(<<@tag_nil, rest::binary>>, _depth), do: {:ok, nil, rest}
    defp decode_value(<<@tag_bool, 0, rest::binary>>, _depth), do: {:ok, false, rest}
    defp decode_value(<<@tag_bool, 1, rest::binary>>, _depth), do: {:ok, true, rest}

    defp decode_value(<<@tag_bool, invalid::8, _rest::binary>>, _depth) do
      {:error, {:invalid_boolean, invalid}}
    end

    defp decode_value(<<@tag_int64, val::signed-big-64, rest::binary>>, _depth) do
      {:ok, val, rest}
    end

    defp decode_value(<<@tag_float64, val::float-big-64, rest::binary>>, _depth) do
      {:ok, val, rest}
    end

    defp decode_value(<<@tag_float64, _invalid::binary-size(8), _rest::binary>>, _depth) do
      {:error, :invalid_float}
    end

    defp decode_value(<<@tag_string, len::big-32, rest::binary>>, _depth) do
      cond do
        len > @max_string_bytes ->
          {:error, {:string_too_large, len}}

        byte_size(rest) < len ->
          {:error, :truncated}

        true ->
          <<str::binary-size(len), tail::binary>> = rest

          if String.valid?(str) do
            {:ok, str, tail}
          else
            {:error, :invalid_utf8}
          end
      end
    end

    defp decode_value(<<@tag_bytes, len::big-32, rest::binary>>, _depth) do
      cond do
        len > @max_binary_bytes ->
          {:error, {:binary_too_large, len}}

        byte_size(rest) < len ->
          {:error, :truncated}

        true ->
          <<bin::binary-size(len), tail::binary>> = rest
          {:ok, {:bytes, bin}, tail}
      end
    end

    defp decode_value(<<@tag_list, count::big-32, rest::binary>>, depth) do
      cond do
        depth >= @max_depth ->
          {:error, :max_depth_exceeded}

        count > @max_collection_length ->
          {:error, {:collection_too_large, count}}

        count > byte_size(rest) ->
          {:error, :truncated}

        true ->
          decode_list(rest, count, depth + 1, [])
      end
    end

    defp decode_value(<<@tag_map, count::big-32, rest::binary>>, depth) do
      cond do
        depth >= @max_depth ->
          {:error, :max_depth_exceeded}

        count > @max_collection_length ->
          {:error, {:collection_too_large, count}}

        count * 5 > byte_size(rest) ->
          {:error, :truncated}

        true ->
          decode_map(rest, count, depth + 1, %{})
      end
    end

    defp decode_value(<<tag::8, _rest::binary>>, _depth)
         when tag in [
                @tag_bool,
                @tag_int64,
                @tag_float64,
                @tag_string,
                @tag_bytes,
                @tag_list,
                @tag_map
              ] do
      {:error, :truncated}
    end

    defp decode_value(<<tag::8, _rest::binary>>, _depth) do
      {:error, {:unknown_tag, tag}}
    end

    defp decode_value(<<>>, _depth) do
      {:error, :truncated}
    end

    defp decode_list(rest, 0, _depth, acc), do: {:ok, :lists.reverse(acc), rest}

    defp decode_list(rest, remaining, depth, acc) do
      case decode_value(rest, depth) do
        {:ok, elem, next_rest} ->
          decode_list(next_rest, remaining - 1, depth, [elem | acc])

        {:error, _reason} = error ->
          error
      end
    end

    defp decode_map(rest, 0, _depth, acc), do: {:ok, acc, rest}

    defp decode_map(<<key_len::big-32, rest::binary>>, remaining, depth, acc) do
      cond do
        key_len > @max_string_bytes ->
          {:error, {:string_too_large, key_len}}

        byte_size(rest) < key_len ->
          {:error, :truncated}

        true ->
          <<key::binary-size(key_len), val_rest::binary>> = rest

          if String.valid?(key) do
            case decode_value(val_rest, depth) do
              {:ok, val, next_rest} ->
                if Map.has_key?(acc, key) do
                  {:error, {:duplicate_map_key, key}}
                else
                  decode_map(next_rest, remaining - 1, depth, Map.put(acc, key, val))
                end

              {:error, _reason} = error ->
                error
            end
          else
            {:error, :invalid_utf8}
          end
      end
    end

    defp decode_map(_truncated, _remaining, _depth, _acc) do
      {:error, :truncated}
    end
  end

  defmodule Transport do
    @moduledoc """
    Behaviour for native plugin channel transports.

    A transport bridges `Vitro.Channel` invocations to an underlying native
    runtime (or an in-memory simulator such as `Vitro.Channel.Transport.Memory`)
    and forwards replies and native events back to subscribed channel PIDs:

      * Reply success: `{:vitro_channel_reply, call_id, payload_bin}`
      * Reply error: `{:vitro_channel_error, call_id, reason}`
      * Native event: `{:vitro_channel_event, plugin, event_name, payload}` (or
        `{:vitro_channel_event_bin, plugin, event_name, payload_bin}`)
    """

    @typedoc "Transport handle (PID, registered name, or implementation-specific reference)."
    @type t :: GenServer.server() | term()

    @typedoc "Monotonic request correlation identifier."
    @type call_id :: pos_integer()

    @doc """
    Dispatches an encoded plugin invocation asynchronously to the transport.
    """
    @callback send_call(
                transport :: t(),
                call_id :: call_id(),
                plugin :: String.t(),
                method :: String.t(),
                payload_bin :: binary()
              ) :: :ok | {:error, term()}

    @doc """
    Subscribes `channel_pid` to receive call replies and native events from
    `transport`.
    """
    @callback subscribe(transport :: t(), channel_pid :: pid()) :: :ok | {:error, term()}

    defmodule Memory do
      @moduledoc """
      Deterministic in-memory `Vitro.Channel.Transport` GenServer for `ExUnit`
      tests.

      Supports registering plugin handler functions (`register_handler/3`),
      simulating native event broadcasts (`emit_event/4`), and inspecting all
      dispatched wire calls (`recorded_calls/1`).

      Registered handlers run asynchronously so slow handlers do not block the
      transport GenServer and channel timeouts can be tested deterministically.
      """

      use GenServer

      @behaviour Vitro.Channel.Transport

      alias Vitro.Channel.Codec

      @typedoc "Plugin handler function receiving `(method, decoded_args)`."
      @type handler_fun :: (String.t(), map() -> {:ok, term()} | :ok | {:error, term()})

      @typedoc "Recorded wire call entry returned by `recorded_calls/1`."
      @type recorded_call :: %{
              call_id: pos_integer(),
              plugin: String.t(),
              method: String.t(),
              args: term(),
              payload_bin: binary()
            }

      @type state :: %__MODULE__{
              handlers: %{optional(String.t()) => handler_fun()},
              subscribers: %{optional(pid()) => reference()},
              calls_rev: [recorded_call()],
              unhandled: :error | :drop
            }

      defstruct handlers: %{},
                subscribers: %{},
                calls_rev: [],
                unhandled: :error

      ## Client API

      @doc """
      Starts a `Vitro.Channel.Transport.Memory` GenServer.

      ## Options

        * `:name` - Optional GenServer registration name.
        * `:handlers` - Optional initial `%{plugin => handler_fun}` map.
        * `:unhandled` - Behavior when no handler is registered for a plugin:
          `:error` (default, replies `{:unknown_plugin, plugin}`) or `:drop`
          (drops the request so caller timeout logic can be exercised).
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
      Registers a deterministic handler function `fun` for `plugin`.

      The function receives `(method, decoded_args)` and returns `{:ok, result}`,
      `:ok`, or `{:error, reason}`.
      """
      @spec register_handler(GenServer.server(), String.t(), handler_fun()) :: :ok
      def register_handler(transport, plugin, fun)
          when is_binary(plugin) and is_function(fun, 2) do
        GenServer.call(transport, {:register_handler, plugin, fun})
      end

      @doc """
      Removes any registered handler for `plugin`.
      """
      @spec unregister_handler(GenServer.server(), String.t()) :: :ok
      def unregister_handler(transport, plugin) when is_binary(plugin) do
        GenServer.call(transport, {:unregister_handler, plugin})
      end

      @doc """
      Simulates a native event from `plugin` and delivers it to all subscribed
      `Vitro.Channel` processes.
      """
      @spec emit_event(GenServer.server(), String.t(), String.t(), term()) :: :ok
      def emit_event(transport, plugin, event_name, payload \\ %{})
          when is_binary(plugin) and is_binary(event_name) do
        GenServer.call(transport, {:emit_event, plugin, event_name, payload})
      end

      @doc """
      Returns all recorded wire calls in chronological order.
      """
      @spec recorded_calls(GenServer.server()) :: [recorded_call()]
      def recorded_calls(transport) do
        GenServer.call(transport, :recorded_calls)
      end

      @doc """
      Clears the recorded call log while preserving handlers and subscribers.
      """
      @spec clear_calls(GenServer.server()) :: :ok
      def clear_calls(transport) do
        GenServer.call(transport, :clear_calls)
      end

      ## GenServer Callbacks

      @impl GenServer
      def init(opts) do
        handlers = Keyword.get(opts, :handlers, %{})
        unhandled = Keyword.get(opts, :unhandled, :error)

        unless is_map(handlers) do
          raise ArgumentError, "invalid :handlers option: #{inspect(handlers)}"
        end

        unless unhandled in [:error, :drop] do
          raise ArgumentError, "invalid :unhandled option: #{inspect(unhandled)}"
        end

        {:ok, %__MODULE__{handlers: handlers, unhandled: unhandled}}
      end

      @impl GenServer
      def handle_call({:register_handler, plugin, fun}, _from, state) do
        {:reply, :ok, %{state | handlers: Map.put(state.handlers, plugin, fun)}}
      end

      def handle_call({:unregister_handler, plugin}, _from, state) do
        {:reply, :ok, %{state | handlers: Map.delete(state.handlers, plugin)}}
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

      def handle_call(:recorded_calls, _from, state) do
        {:reply, Enum.reverse(state.calls_rev), state}
      end

      def handle_call(:clear_calls, _from, state) do
        {:reply, :ok, %{state | calls_rev: []}}
      end

      def handle_call({:send_call, call_id, plugin, method, payload_bin}, _from, state) do
        decoded_args =
          case Codec.decode(payload_bin) do
            {:ok, args} -> args
            {:error, _} -> nil
          end

        entry = %{
          call_id: call_id,
          plugin: plugin,
          method: method,
          args: decoded_args,
          payload_bin: payload_bin
        }

        subscribers = Map.keys(state.subscribers)
        handler = Map.get(state.handlers, plugin)
        unhandled = state.unhandled

        spawn(fn ->
          dispatch_async(subscribers, handler, unhandled, call_id, plugin, method, payload_bin)
        end)

        {:reply, :ok, %{state | calls_rev: [entry | state.calls_rev]}}
      end

      @impl GenServer
      def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
        {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}
      end

      def handle_info(_other, state) do
        {:noreply, state}
      end

      defp dispatch_async(_subscribers, nil, :drop, _call_id, _plugin, _method, _payload_bin) do
        :ok
      end

      defp dispatch_async(subscribers, nil, :error, call_id, plugin, _method, _payload_bin) do
        broadcast(subscribers, {:vitro_channel_error, call_id, {:unknown_plugin, plugin}})
      end

      defp dispatch_async(subscribers, handler, _unhandled, call_id, _plugin, method, payload_bin) do
        msg =
          case Codec.decode(payload_bin) do
            {:ok, args} ->
              run_handler(handler, call_id, method, args)

            {:error, reason} ->
              {:vitro_channel_error, call_id, {:decode_error, reason}}
          end

        broadcast(subscribers, msg)
      end

      defp run_handler(handler, call_id, method, args) do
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
  end

  alias Vitro.Channel.Codec
  alias Vitro.Channel.Transport

  @default_timeout 5_000

  @typedoc "In-process Elixir plugin handler function."
  @type handler_fun :: (String.t(), map() -> {:ok, term()} | :ok | {:error, term()})

  @typedoc "Configured transport `{module, server}` pair."
  @type transport_spec :: {module(), Transport.t()}

  @type state :: %__MODULE__{
          transport: nil | transport_spec(),
          handlers: %{optional(String.t()) => handler_fun()},
          pending: %{optional(pos_integer()) => {GenServer.from(), reference()}},
          next_call_id: pos_integer(),
          subscriptions: %{optional({String.t(), String.t()}) => MapSet.t(pid())},
          monitors: %{optional(pid()) => {reference(), MapSet.t({String.t(), String.t()})}},
          default_timeout: pos_integer() | :infinity
        }

  defstruct transport: nil,
            handlers: %{},
            pending: %{},
            next_call_id: 1,
            subscriptions: %{},
            monitors: %{},
            default_timeout: @default_timeout

  ## Client API

  @doc """
  Starts a `Vitro.Channel` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:transport` - Optional transport specification: `nil`, a transport server
      PID/name (using `Vitro.Channel.Transport.Memory`), or `{module, server}`.
    * `:transport_module` - Overrides the transport callback module when
      `:transport` is passed as a bare PID or name.
    * `:handlers` - Optional initial `%{plugin => handler_fun}` map of
      in-process Elixir handlers.
    * `:default_timeout` - Default invocation timeout in milliseconds or
      `:infinity` (defaults to `5_000`).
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

  @doc """
  Invokes `method` on `plugin` with `args` through `channel`.

  Dispatches to an in-process Elixir handler if one is registered for `plugin`;
  otherwise encodes `args` with `Vitro.Channel.Codec` and sends the call over
  the configured `Vitro.Channel.Transport`.

  ## Options

    * `:timeout` - Maximum wait time in milliseconds or `:infinity`
      (defaults to the channel's `:default_timeout`, which is `5_000`).
  """
  @spec invoke(GenServer.server(), String.t(), String.t(), map(), keyword()) ::
          {:ok, term()} | {:error, term()}
  def invoke(channel, plugin, method, args \\ %{}, opts \\ [])
      when is_binary(plugin) and is_binary(method) and is_list(opts) do
    with :ok <- validate_timeout_opt(Keyword.get(opts, :timeout)),
         {:ok, payload_bin} <- Codec.encode(args) do
      timeout = Keyword.get(opts, :timeout)

      call_timeout =
        case timeout do
          nil -> :infinity
          :infinity -> :infinity
          ms -> ms + 1_000
        end

      GenServer.call(channel, {:invoke, plugin, method, args, payload_bin, timeout}, call_timeout)
    end
  end

  @doc """
  Registers an in-process Elixir handler `fun` for `plugin` on `channel`.

  In-process handlers take precedence over the configured native transport and
  receive `(method, args)`.
  """
  @spec register_handler(GenServer.server(), String.t(), handler_fun()) :: :ok
  def register_handler(channel, plugin, fun)
      when is_binary(plugin) and is_function(fun, 2) do
    GenServer.call(channel, {:register_handler, plugin, fun})
  end

  @doc """
  Unregisters any in-process Elixir handler for `plugin` on `channel`.
  """
  @spec unregister_handler(GenServer.server(), String.t()) :: :ok
  def unregister_handler(channel, plugin) when is_binary(plugin) do
    GenServer.call(channel, {:unregister_handler, plugin})
  end

  @doc """
  Subscribes `pid` (defaults to `self()`) to native events matching
  `{plugin, event_name}`.

  Subscribed processes receive `{:vitro_channel_event, plugin, event_name, payload}`
  messages and are automatically monitored so exited subscribers are cleaned up
  on `:DOWN`.
  """
  @spec subscribe(GenServer.server(), String.t(), String.t(), pid()) :: :ok
  def subscribe(channel, plugin, event_name, pid \\ self())
      when is_binary(plugin) and is_binary(event_name) and is_pid(pid) do
    GenServer.call(channel, {:subscribe, plugin, event_name, pid})
  end

  @doc """
  Unsubscribes `pid` (defaults to `self()`) from `{plugin, event_name}` events.
  """
  @spec unsubscribe(GenServer.server(), String.t(), String.t(), pid()) :: :ok
  def unsubscribe(channel, plugin, event_name, pid \\ self())
      when is_binary(plugin) and is_binary(event_name) and is_pid(pid) do
    GenServer.call(channel, {:unsubscribe, plugin, event_name, pid})
  end

  @doc """
  Returns the list of PIDs currently subscribed to `{plugin, event_name}`.
  """
  @spec subscribers(GenServer.server(), String.t(), String.t()) :: [pid()]
  def subscribers(channel, plugin, event_name)
      when is_binary(plugin) and is_binary(event_name) do
    GenServer.call(channel, {:subscribers, plugin, event_name})
  end

  @doc """
  Emits an event directly through `channel` to all processes subscribed to
  `{plugin, event_name}`.
  """
  @spec emit_event(GenServer.server(), String.t(), String.t(), term()) :: :ok
  def emit_event(channel, plugin, event_name, payload \\ %{})
      when is_binary(plugin) and is_binary(event_name) do
    GenServer.call(channel, {:emit_event, plugin, event_name, payload})
  end

  ## GenServer Callbacks

  @impl GenServer
  def init(opts) do
    transport =
      normalize_transport(Keyword.get(opts, :transport), Keyword.get(opts, :transport_module))

    handlers = Keyword.get(opts, :handlers, %{})
    default_timeout = Keyword.get(opts, :default_timeout, @default_timeout)

    unless is_map(handlers) do
      raise ArgumentError, "invalid :handlers option: #{inspect(handlers)}"
    end

    case validate_timeout_opt(default_timeout) do
      :ok ->
        :ok

      {:error, reason} ->
        raise ArgumentError, "invalid :default_timeout option: #{inspect(reason)}"
    end

    case transport do
      {mod, server} ->
        case mod.subscribe(server, self()) do
          :ok ->
            :ok

          {:error, reason} ->
            raise ArgumentError, "failed to subscribe to transport: #{inspect(reason)}"
        end

      nil ->
        :ok
    end

    {:ok,
     %__MODULE__{
       transport: transport,
       handlers: handlers,
       default_timeout: default_timeout
     }}
  end

  @impl GenServer
  def handle_call({:register_handler, plugin, fun}, _from, state) do
    {:reply, :ok, %{state | handlers: Map.put(state.handlers, plugin, fun)}}
  end

  def handle_call({:unregister_handler, plugin}, _from, state) do
    {:reply, :ok, %{state | handlers: Map.delete(state.handlers, plugin)}}
  end

  def handle_call({:subscribe, plugin, event_name, pid}, _from, state) do
    key = {plugin, event_name}

    subscriptions =
      Map.update(state.subscriptions, key, MapSet.new([pid]), &MapSet.put(&1, pid))

    monitors =
      case Map.fetch(state.monitors, pid) do
        {:ok, {ref, keys}} ->
          Map.put(state.monitors, pid, {ref, MapSet.put(keys, key)})

        :error ->
          ref = Process.monitor(pid)
          Map.put(state.monitors, pid, {ref, MapSet.new([key])})
      end

    {:reply, :ok, %{state | subscriptions: subscriptions, monitors: monitors}}
  end

  def handle_call({:unsubscribe, plugin, event_name, pid}, _from, state) do
    key = {plugin, event_name}
    subscriptions = remove_subscription(state.subscriptions, key, pid)

    monitors =
      case Map.fetch(state.monitors, pid) do
        {:ok, {ref, keys}} ->
          remaining = MapSet.delete(keys, key)

          if MapSet.size(remaining) == 0 do
            Process.demonitor(ref, [:flush])
            Map.delete(state.monitors, pid)
          else
            Map.put(state.monitors, pid, {ref, remaining})
          end

        :error ->
          state.monitors
      end

    {:reply, :ok, %{state | subscriptions: subscriptions, monitors: monitors}}
  end

  def handle_call({:subscribers, plugin, event_name}, _from, state) do
    pids =
      state.subscriptions
      |> Map.get({plugin, event_name}, MapSet.new())
      |> MapSet.to_list()

    {:reply, pids, state}
  end

  def handle_call({:emit_event, plugin, event_name, payload}, _from, state) do
    deliver_event(state.subscriptions, plugin, event_name, payload)
    {:reply, :ok, state}
  end

  def handle_call({:invoke, plugin, method, args, payload_bin, timeout_opt}, from, state) do
    case Map.fetch(state.handlers, plugin) do
      {:ok, handler} ->
        reply = invoke_local_handler(handler, method, args)
        {:reply, reply, state}

      :error ->
        dispatch_transport_call(state, from, plugin, method, payload_bin, timeout_opt)
    end
  end

  @impl GenServer
  def handle_info({:vitro_channel_reply, call_id, payload_bin}, state)
      when is_binary(payload_bin) do
    case Map.pop(state.pending, call_id) do
      {nil, _pending} ->
        {:noreply, state}

      {{from, timer_ref}, pending} ->
        cancel_timer(timer_ref)
        reply = Codec.decode(payload_bin)
        GenServer.reply(from, reply)
        {:noreply, %{state | pending: pending}}
    end
  end

  def handle_info({:vitro_channel_error, call_id, reason}, state) do
    case Map.pop(state.pending, call_id) do
      {nil, _pending} ->
        {:noreply, state}

      {{from, timer_ref}, pending} ->
        cancel_timer(timer_ref)
        GenServer.reply(from, {:error, reason})
        {:noreply, %{state | pending: pending}}
    end
  end

  def handle_info({:call_timeout, call_id}, state) do
    case Map.pop(state.pending, call_id) do
      {nil, _pending} ->
        {:noreply, state}

      {{from, _timer_ref}, pending} ->
        GenServer.reply(from, {:error, :timeout})
        {:noreply, %{state | pending: pending}}
    end
  end

  def handle_info({:vitro_channel_event, plugin, event_name, payload}, state)
      when is_binary(plugin) and is_binary(event_name) do
    deliver_event(state.subscriptions, plugin, event_name, payload)
    {:noreply, state}
  end

  def handle_info({:vitro_channel_event_bin, plugin, event_name, payload_bin}, state)
      when is_binary(plugin) and is_binary(event_name) and is_binary(payload_bin) do
    case Codec.decode(payload_bin) do
      {:ok, payload} -> deliver_event(state.subscriptions, plugin, event_name, payload)
      {:error, _reason} -> :ok
    end

    {:noreply, state}
  end

  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    case Map.pop(state.monitors, pid) do
      {nil, _monitors} ->
        {:noreply, state}

      {{_ref, keys}, monitors} ->
        subscriptions =
          Enum.reduce(keys, state.subscriptions, fn key, acc ->
            remove_subscription(acc, key, pid)
          end)

        {:noreply, %{state | subscriptions: subscriptions, monitors: monitors}}
    end
  end

  def handle_info(_other, state) do
    {:noreply, state}
  end

  ## Internal Helpers

  defp normalize_transport(nil, _mod), do: nil

  defp normalize_transport({mod, server}, _mod) when is_atom(mod) do
    {mod, server}
  end

  defp normalize_transport(server, nil) do
    {Transport.Memory, server}
  end

  defp normalize_transport(server, mod) when is_atom(mod) do
    {mod, server}
  end

  defp validate_timeout_opt(nil), do: :ok
  defp validate_timeout_opt(:infinity), do: :ok
  defp validate_timeout_opt(ms) when is_integer(ms) and ms > 0, do: :ok
  defp validate_timeout_opt(other), do: {:error, {:invalid_timeout, other}}

  defp invoke_local_handler(handler, method, args) do
    case handler.(method, args) do
      :ok -> {:ok, nil}
      {:ok, _result} = ok -> ok
      {:error, _reason} = error -> error
      other -> {:error, {:invalid_handler_return, other}}
    end
  rescue
    exception ->
      {:error, {:handler_exception, Exception.message(exception)}}
  end

  defp dispatch_transport_call(%{transport: nil} = state, _from, plugin, _method, _bin, _timeout) do
    {:reply, {:error, {:no_handler, plugin}}, state}
  end

  defp dispatch_transport_call(
         %{transport: {mod, server}} = state,
         from,
         plugin,
         method,
         payload_bin,
         timeout_opt
       ) do
    call_id = state.next_call_id
    timeout = timeout_opt || state.default_timeout

    case mod.send_call(server, call_id, plugin, method, payload_bin) do
      :ok ->
        timer_ref = start_call_timer(call_id, timeout)
        pending = Map.put(state.pending, call_id, {from, timer_ref})
        {:noreply, %{state | pending: pending, next_call_id: call_id + 1}}

      {:error, _reason} = error ->
        {:reply, error, %{state | next_call_id: call_id + 1}}
    end
  end

  defp start_call_timer(_call_id, :infinity), do: nil

  defp start_call_timer(call_id, timeout_ms) do
    Process.send_after(self(), {:call_timeout, call_id}, timeout_ms)
  end

  defp cancel_timer(nil), do: :ok

  defp cancel_timer(ref) do
    Process.cancel_timer(ref)
    :ok
  end

  defp remove_subscription(subscriptions, key, pid) do
    case Map.fetch(subscriptions, key) do
      {:ok, pids} ->
        remaining = MapSet.delete(pids, pid)

        if MapSet.size(remaining) == 0 do
          Map.delete(subscriptions, key)
        else
          Map.put(subscriptions, key, remaining)
        end

      :error ->
        subscriptions
    end
  end

  defp deliver_event(subscriptions, plugin, event_name, payload) do
    msg = {:vitro_channel_event, plugin, event_name, payload}

    subscriptions
    |> Map.get({plugin, event_name}, MapSet.new())
    |> Enum.each(fn pid -> send(pid, msg) end)
  end
end
