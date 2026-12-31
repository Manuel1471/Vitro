defmodule Vitro.Plugins.Share do
  @moduledoc """
  Official reference plugin for native platform share sheets.

  Provides `share_text/2,3` and `share_file/2,3`, plus `memory_handler/0` for
  deterministic `ExUnit` tests.
  """

  use Vitro.Plugin, name: "share", capabilities: [:share_text, :share_file]

  @doc """
  Presents the native share sheet for `text`.

  ## Options

    * `:title` - Optional share sheet title string.
    * `:subject` - Optional email/message subject string.
    * `:timeout` - Channel invocation timeout in milliseconds.
  """
  @spec share_text(GenServer.server(), String.t(), keyword()) :: :ok | {:error, term()}
  def share_text(channel, text, opts \\ [])

  def share_text(channel, text, opts)
      when is_binary(text) and byte_size(text) > 0 and is_list(opts) do
    {share_opts, channel_opts} = Keyword.split(opts, [:title, :subject])

    payload =
      %{"text" => text}
      |> maybe_put("title", Keyword.get(share_opts, :title))
      |> maybe_put("subject", Keyword.get(share_opts, :subject))

    case invoke(channel, "share_text", payload, channel_opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def share_text(_channel, text, _opts) do
    {:error, {:invalid_text, text}}
  end

  @doc """
  Presents the native share sheet for the file at `path`.

  ## Options

    * `:mime_type` - Optional MIME type hint (e.g. `"application/pdf"`).
    * `:title` - Optional share sheet title string.
    * `:timeout` - Channel invocation timeout in milliseconds.
  """
  @spec share_file(GenServer.server(), String.t(), keyword()) :: :ok | {:error, term()}
  def share_file(channel, path, opts \\ [])

  def share_file(channel, path, opts)
      when is_binary(path) and byte_size(path) > 0 and is_list(opts) do
    {share_opts, channel_opts} = Keyword.split(opts, [:mime_type, :title])

    payload =
      %{"path" => path}
      |> maybe_put("mime_type", Keyword.get(share_opts, :mime_type))
      |> maybe_put("title", Keyword.get(share_opts, :title))

    case invoke(channel, "share_file", payload, channel_opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def share_file(_channel, path, _opts) do
    {:error, {:invalid_path, path}}
  end

  @doc """
  Returns an in-memory fallback handler suitable for `Vitro.Channel.register_handler/3`
  or `Vitro.Channel.Transport.Memory.register_handler/3`.
  """
  @spec memory_handler() :: (String.t(), map() -> {:ok, map()} | {:error, term()})
  def memory_handler do
    fn
      "share_text", %{"text" => text} when is_binary(text) and byte_size(text) > 0 ->
        {:ok, %{"shared" => true, "kind" => "text"}}

      "share_text", _args ->
        {:error, :invalid_text}

      "share_file", %{"path" => path} when is_binary(path) and byte_size(path) > 0 ->
        {:ok, %{"shared" => true, "kind" => "file", "path" => path}}

      "share_file", _args ->
        {:error, :invalid_path}

      method, _args ->
        {:error, {:unknown_method, method}}
    end
  end

  defp maybe_put(map, _key, nil), do: map
  defp maybe_put(map, key, val) when is_binary(val), do: Map.put(map, key, val)
end
