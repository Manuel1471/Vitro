defmodule Vitro.Plugins.DeviceInfo do
  @moduledoc """
  Official reference plugin for querying host device metadata (`os`, `platform`,
  `arch`, `locale`, and `dark_mode`).

  Provides `info/1,2` and `memory_handler/0,1` for deterministic `ExUnit` tests.
  """

  use Vitro.Plugin, name: "device_info", capabilities: [:info]

  @typedoc "Normalized host device metadata map."
  @type info_map :: %{
          os: String.t(),
          platform: String.t(),
          arch: String.t(),
          locale: String.t(),
          dark_mode: boolean()
        }

  @doc """
  Fetches host device information (`:os`, `:platform`, `:arch`, `:locale`, and
  `:dark_mode`) via `channel`.
  """
  @spec info(GenServer.server(), keyword()) :: {:ok, info_map()} | {:error, term()}
  def info(channel, opts \\ []) when is_list(opts) do
    case invoke(channel, "info", %{}, opts) do
      {:ok,
       %{
         "os" => os,
         "platform" => platform,
         "arch" => arch,
         "locale" => locale,
         "dark_mode" => dark_mode
       }}
      when is_binary(os) and is_binary(platform) and is_binary(arch) and is_binary(locale) and
             is_boolean(dark_mode) ->
        {:ok,
         %{
           os: os,
           platform: platform,
           arch: arch,
           locale: locale,
           dark_mode: dark_mode
         }}

      {:ok, other} ->
        {:error, {:unexpected_reply, other}}

      {:error, _reason} = error ->
        error
    end
  end

  @doc """
  Returns an in-memory fallback handler suitable for `Vitro.Channel.register_handler/3`
  or `Vitro.Channel.Transport.Memory.register_handler/3`.

  ## Options

    * `:os` - OS name/version string (defaults to `"macOS"`).
    * `:platform` - Platform category string (defaults to `"desktop"`).
    * `:arch` - CPU architecture string (defaults to `"arm64"`).
    * `:locale` - Locale identifier (defaults to `"en_US"`).
    * `:dark_mode` - Dark mode flag (defaults to `false`).
  """
  @spec memory_handler(keyword()) :: (String.t(), map() -> {:ok, map()} | {:error, term()})
  def memory_handler(opts \\ []) when is_list(opts) do
    info_payload = %{
      "os" => Keyword.get(opts, :os, "macOS"),
      "platform" => Keyword.get(opts, :platform, "desktop"),
      "arch" => Keyword.get(opts, :arch, "arm64"),
      "locale" => Keyword.get(opts, :locale, "en_US"),
      "dark_mode" => Keyword.get(opts, :dark_mode, false)
    }

    fn
      "info", _args ->
        {:ok, info_payload}

      method, _args ->
        {:error, {:unknown_method, method}}
    end
  end
end
