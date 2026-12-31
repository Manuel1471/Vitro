defmodule Vitro.Plugin do
  @moduledoc """
  Behaviour and macro helper for Vitro native plugins.

  Modules implementing `Vitro.Plugin` expose a canonical string `plugin_name/0`
  matching their native handler registration and a list of `capabilities/0`
  atoms describing supported operations.

  ## Usage

      defmodule MyApp.Plugins.Clipboard do
        use Vitro.Plugin, name: "clipboard", capabilities: [:read, :write]

        @spec write_text(GenServer.server(), String.t()) :: :ok | {:error, term()}
        def write_text(channel, text) when is_binary(text) do
          case invoke(channel, "write", %{"text" => text}) do
            {:ok, _} -> :ok
            {:error, _} = err -> err
          end
        end
      end

  Using `Vitro.Plugin` injects:

    * `@behaviour Vitro.Plugin`
    * `plugin_name/0` returning the configured `:name`
    * `capabilities/0` (overridable, defaulting to `:capabilities` option or `[]`)
    * `invoke/2,3,4` and `subscribe/2,3` / `unsubscribe/2,3` wrappers bound to
      `Vitro.Channel` and `plugin_name/0`
  """

  @doc """
  Returns the canonical native channel identifier for this plugin.
  """
  @callback plugin_name() :: String.t()

  @doc """
  Returns the list of capability atoms provided by this plugin.
  """
  @callback capabilities() :: [atom()]

  @doc """
  Configures a module as a `Vitro.Plugin` bound to `:name` with optional
  `:capabilities`.
  """
  defmacro __using__(opts) do
    name = Keyword.fetch!(opts, :name)
    capabilities = Keyword.get(opts, :capabilities, [])

    unless is_binary(name) and byte_size(name) > 0 do
      raise ArgumentError,
            "use Vitro.Plugin requires a non-empty string :name, got: #{inspect(name)}"
    end

    unless is_list(capabilities) and Enum.all?(capabilities, &is_atom/1) do
      raise ArgumentError,
            "use Vitro.Plugin :capabilities must be a list of atoms, got: #{inspect(capabilities)}"
    end

    quote bind_quoted: [name: name, capabilities: capabilities] do
      @behaviour Vitro.Plugin

      @vitro_plugin_name name
      @vitro_plugin_capabilities capabilities

      @doc """
      Returns the canonical native plugin name (`#{inspect(@vitro_plugin_name)}`).
      """
      @impl Vitro.Plugin
      @spec plugin_name() :: String.t()
      def plugin_name, do: @vitro_plugin_name

      @doc """
      Returns the capability atoms advertised by `#{inspect(__MODULE__)}`.
      """
      @impl Vitro.Plugin
      @spec capabilities() :: [atom()]
      def capabilities, do: @vitro_plugin_capabilities

      defoverridable capabilities: 0

      @doc """
      Invokes `method` on `#{inspect(@vitro_plugin_name)}` via `channel`.
      """
      @spec invoke(GenServer.server(), String.t(), map(), keyword()) ::
              {:ok, term()} | {:error, term()}
      def invoke(channel, method, args \\ %{}, opts \\ [])
          when is_binary(method) and is_map(args) and is_list(opts) do
        Vitro.Channel.invoke(channel, @vitro_plugin_name, method, args, opts)
      end

      @doc """
      Subscribes `pid` (defaults to `self()`) to `event_name` events emitted by
      `#{inspect(@vitro_plugin_name)}` on `channel`.
      """
      @spec subscribe(GenServer.server(), String.t(), pid()) :: :ok
      def subscribe(channel, event_name, pid \\ self())
          when is_binary(event_name) and is_pid(pid) do
        Vitro.Channel.subscribe(channel, @vitro_plugin_name, event_name, pid)
      end

      @doc """
      Unsubscribes `pid` (defaults to `self()`) from `event_name` events emitted
      by `#{inspect(@vitro_plugin_name)}` on `channel`.
      """
      @spec unsubscribe(GenServer.server(), String.t(), pid()) :: :ok
      def unsubscribe(channel, event_name, pid \\ self())
          when is_binary(event_name) and is_pid(pid) do
        Vitro.Channel.unsubscribe(channel, @vitro_plugin_name, event_name, pid)
      end
    end
  end
end
