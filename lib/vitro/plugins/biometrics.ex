defmodule Vitro.Plugins.Biometrics do
  @moduledoc """
  Official reference plugin for native biometric authentication
  (Face ID / Touch ID on Apple platforms, BiometricPrompt on Android,
  Windows Hello on Windows).

  Provides `available?/1,2` and `authenticate/2,3` with a prompt `reason` and
  optional `:fallback_title`, plus `memory_handler/0,1` for deterministic testing.
  """

  use Vitro.Plugin, name: "biometrics", capabilities: [:available, :authenticate]

  @typedoc "Result of a biometric authentication prompt."
  @type auth_result ::
          {:ok, :authenticated}
          | {:error, :cancelled | :unavailable | :failed | term()}

  @doc """
  Checks whether biometric authentication is available and enrolled on the
  current device.
  """
  @spec available?(GenServer.server(), keyword()) :: {:ok, boolean()} | {:error, term()}
  def available?(channel, opts \\ []) when is_list(opts) do
    case invoke(channel, "available", %{}, opts) do
      {:ok, %{"available" => available}} when is_boolean(available) -> {:ok, available}
      {:ok, other} -> {:error, {:unexpected_reply, other}}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Prompts the user for biometric authentication with `reason`.

  Accepts either:

    * `authenticate(channel, reason, opts \\\\ [])` where `reason` is a string
      and `opts` may include `:fallback_title` (string) and `:timeout`.
    * `authenticate(channel, params)` where `params` is a map or keyword list
      containing `:reason` (or `"reason"`) and optional `:fallback_title` (or
      `"fallback_title"`).
  """
  @spec authenticate(GenServer.server(), String.t() | map() | keyword(), keyword()) ::
          auth_result()
  def authenticate(channel, reason_or_params, opts \\ [])

  def authenticate(channel, reason, opts)
      when is_binary(reason) and byte_size(reason) > 0 and is_list(opts) do
    {fallback_title, channel_opts} = Keyword.pop(opts, :fallback_title)
    do_authenticate(channel, reason, fallback_title, channel_opts)
  end

  def authenticate(channel, params, opts) when is_list(params) and is_list(opts) do
    reason = Keyword.get(params, :reason)
    fallback_title = Keyword.get(params, :fallback_title, Keyword.get(opts, :fallback_title))
    channel_opts = Keyword.drop(opts, [:fallback_title])

    if is_binary(reason) and byte_size(reason) > 0 do
      do_authenticate(channel, reason, fallback_title, channel_opts)
    else
      {:error, {:invalid_reason, reason}}
    end
  end

  def authenticate(channel, params, opts) when is_map(params) and is_list(opts) do
    reason = Map.get(params, :reason, Map.get(params, "reason"))

    fallback_title =
      Map.get(
        params,
        :fallback_title,
        Map.get(params, "fallback_title", Keyword.get(opts, :fallback_title))
      )

    channel_opts = Keyword.drop(opts, [:fallback_title])

    if is_binary(reason) and byte_size(reason) > 0 do
      do_authenticate(channel, reason, fallback_title, channel_opts)
    else
      {:error, {:invalid_reason, reason}}
    end
  end

  def authenticate(_channel, reason, _opts) do
    {:error, {:invalid_reason, reason}}
  end

  @doc """
  Returns an in-memory fallback handler suitable for `Vitro.Channel.register_handler/3`
  or `Vitro.Channel.Transport.Memory.register_handler/3`.

  ## Options

    * `:available` - Whether biometrics report as available (defaults to `true`).
    * `:outcome` - Authentication outcome: `:authenticated` (default),
      `:cancelled`, `:unavailable`, `:failed`, or `{:error, reason}`.
  """
  @spec memory_handler(keyword()) :: (String.t(), map() -> {:ok, map()} | {:error, term()})
  def memory_handler(opts \\ []) when is_list(opts) do
    available = Keyword.get(opts, :available, true)
    outcome = Keyword.get(opts, :outcome, :authenticated)

    fn
      "available", _args ->
        {:ok, %{"available" => available}}

      "authenticate", %{"reason" => reason} when is_binary(reason) and byte_size(reason) > 0 ->
        cond do
          not available ->
            {:ok, %{"authenticated" => false, "error" => "unavailable"}}

          outcome == :authenticated ->
            {:ok, %{"authenticated" => true}}

          outcome in [:cancelled, :unavailable, :failed] ->
            {:ok, %{"authenticated" => false, "error" => Atom.to_string(outcome)}}

          match?({:error, _}, outcome) ->
            outcome

          true ->
            {:ok, %{"authenticated" => false, "error" => to_string(outcome)}}
        end

      "authenticate", _args ->
        {:error, :invalid_reason}

      method, _args ->
        {:error, {:unknown_method, method}}
    end
  end

  defp do_authenticate(channel, reason, fallback_title, channel_opts) do
    payload =
      case fallback_title do
        title when is_binary(title) and byte_size(title) > 0 ->
          %{"reason" => reason, "fallback_title" => title}

        _ ->
          %{"reason" => reason}
      end

    case invoke(channel, "authenticate", payload, channel_opts) do
      {:ok, %{"authenticated" => true}} ->
        {:ok, :authenticated}

      {:ok, %{"authenticated" => false, "error" => "cancelled"}} ->
        {:error, :cancelled}

      {:ok, %{"authenticated" => false, "error" => "unavailable"}} ->
        {:error, :unavailable}

      {:ok, %{"authenticated" => false, "error" => "failed"}} ->
        {:error, :failed}

      {:ok, %{"authenticated" => false, "error" => reason_str}} ->
        {:error, reason_str}

      {:ok, %{"authenticated" => false}} ->
        {:error, :failed}

      {:ok, other} ->
        {:error, {:unexpected_reply, other}}

      {:error, _reason} = error ->
        error
    end
  end
end
