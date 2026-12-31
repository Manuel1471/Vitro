defmodule Vitro.Plugins.SecureStorage do
  @moduledoc """
  Official reference plugin for OS-backed encrypted key/value storage
  (Keychain on macOS/iOS, Keystore on Android, Secret Service/DPAPI on desktop).

  Provides `put/3,4`, `get/2,3`, `delete/2,3`, and `has_key?/2,3`, plus a
  stateful `Agent`-backed `memory_handler/0` for deterministic `ExUnit` tests.
  """

  use Vitro.Plugin, name: "secure_storage", capabilities: [:put, :get, :delete, :has_key]

  @typedoc "Stored value (UTF-8 string or raw `{:bytes, binary()}` payload)."
  @type value :: String.t() | {:bytes, binary()}

  @doc """
  Stores `value` under `key` in the platform secure storage.
  """
  @spec put(GenServer.server(), String.t(), value(), keyword()) :: :ok | {:error, term()}
  def put(channel, key, value, opts \\ [])

  def put(channel, key, value, opts)
      when is_binary(key) and byte_size(key) > 0 and is_list(opts) and
             (is_binary(value) or
                (is_tuple(value) and tuple_size(value) == 2 and elem(value, 0) == :bytes and
                   is_binary(elem(value, 1)))) do
    case invoke(channel, "put", %{"key" => key, "value" => value}, opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def put(_channel, key, _value, _opts) when not is_binary(key) or byte_size(key) == 0 do
    {:error, {:invalid_key, key}}
  end

  def put(_channel, _key, value, _opts) do
    {:error, {:invalid_value, value}}
  end

  @doc """
  Fetches the value associated with `key`, returning `{:ok, value}` or
  `{:error, :not_found}`.
  """
  @spec get(GenServer.server(), String.t(), keyword()) :: {:ok, value()} | {:error, term()}
  def get(channel, key, opts \\ [])

  def get(channel, key, opts) when is_binary(key) and byte_size(key) > 0 and is_list(opts) do
    case invoke(channel, "get", %{"key" => key}, opts) do
      {:ok, %{"found" => true, "value" => value}} -> {:ok, value}
      {:ok, %{"found" => false}} -> {:error, :not_found}
      {:ok, %{"value" => nil}} -> {:error, :not_found}
      {:ok, %{"value" => value}} -> {:ok, value}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      {:error, _reason} = error -> error
    end
  end

  def get(_channel, key, _opts) do
    {:error, {:invalid_key, key}}
  end

  @doc """
  Deletes any entry stored under `key`.
  """
  @spec delete(GenServer.server(), String.t(), keyword()) :: :ok | {:error, term()}
  def delete(channel, key, opts \\ [])

  def delete(channel, key, opts) when is_binary(key) and byte_size(key) > 0 and is_list(opts) do
    case invoke(channel, "delete", %{"key" => key}, opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def delete(_channel, key, _opts) do
    {:error, {:invalid_key, key}}
  end

  @doc """
  Checks whether `key` exists in secure storage, returning `{:ok, boolean()}`.
  """
  @spec has_key?(GenServer.server(), String.t(), keyword()) ::
          {:ok, boolean()} | {:error, term()}
  def has_key?(channel, key, opts \\ [])

  def has_key?(channel, key, opts)
      when is_binary(key) and byte_size(key) > 0 and is_list(opts) do
    case invoke(channel, "has_key", %{"key" => key}, opts) do
      {:ok, %{"exists" => exists}} when is_boolean(exists) -> {:ok, exists}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      {:error, _reason} = error -> error
    end
  end

  def has_key?(_channel, key, _opts) do
    {:error, {:invalid_key, key}}
  end

  @doc """
  Returns a stateful `Agent`-backed in-memory handler suitable for
  `Vitro.Channel.register_handler/3` or
  `Vitro.Channel.Transport.Memory.register_handler/3`.
  """
  @spec memory_handler() :: (String.t(), map() -> {:ok, map()} | {:error, term()})
  def memory_handler do
    {:ok, store} = Agent.start_link(fn -> %{} end)

    fn
      "put", %{"key" => key, "value" => value} when is_binary(key) and byte_size(key) > 0 ->
        Agent.update(store, &Map.put(&1, key, value))
        {:ok, %{"stored" => true}}

      "get", %{"key" => key} when is_binary(key) ->
        case Agent.get(store, &Map.fetch(&1, key)) do
          {:ok, value} -> {:ok, %{"found" => true, "value" => value}}
          :error -> {:ok, %{"found" => false}}
        end

      "delete", %{"key" => key} when is_binary(key) ->
        Agent.update(store, &Map.delete(&1, key))
        {:ok, %{"deleted" => true}}

      "has_key", %{"key" => key} when is_binary(key) ->
        exists = Agent.get(store, &Map.has_key?(&1, key))
        {:ok, %{"exists" => exists}}

      method, _args ->
        {:error, {:unknown_method, method}}
    end
  end
end
