defmodule Vitro.Plugins.Haptics do
  @moduledoc """
  Official reference plugin for native tactile haptic feedback.

  Wraps the `"haptics"` channel plugin with typed Elixir helpers for impact,
  notification, and selection feedback, plus `memory_handler/0` for headless
  `ExUnit` testing.
  """

  use Vitro.Plugin, name: "haptics", capabilities: [:impact, :notification, :selection]

  @typedoc "Impact feedback intensity."
  @type impact_style :: :light | :medium | :heavy

  @typedoc "Semantic notification feedback type."
  @type notification_type :: :success | :warning | :error

  @impact_styles [:light, :medium, :heavy]
  @notification_types [:success, :warning, :error]

  @doc """
  Triggers a tactile impact haptic pulse with the given `style`
  (`:light`, `:medium`, or `:heavy`).
  """
  @spec impact(GenServer.server(), impact_style(), keyword()) :: :ok | {:error, term()}
  def impact(channel, style, opts \\ [])

  def impact(channel, style, opts)
      when style in @impact_styles and is_list(opts) do
    case invoke(channel, "impact", %{"style" => Atom.to_string(style)}, opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def impact(_channel, style, _opts) do
    {:error, {:invalid_style, style}}
  end

  @doc """
  Triggers a semantic notification haptic pattern (`:success`, `:warning`, or
  `:error`).
  """
  @spec notification(GenServer.server(), notification_type(), keyword()) :: :ok | {:error, term()}
  def notification(channel, type, opts \\ [])

  def notification(channel, type, opts)
      when type in @notification_types and is_list(opts) do
    case invoke(channel, "notification", %{"type" => Atom.to_string(type)}, opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  def notification(_channel, type, _opts) do
    {:error, {:invalid_notification_type, type}}
  end

  @doc """
  Triggers a subtle selection-change haptic tick.
  """
  @spec selection(GenServer.server(), keyword()) :: :ok | {:error, term()}
  def selection(channel, opts \\ []) when is_list(opts) do
    case invoke(channel, "selection", %{}, opts) do
      {:ok, _result} -> :ok
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Returns an in-memory fallback handler suitable for `Vitro.Channel.register_handler/3`
  or `Vitro.Channel.Transport.Memory.register_handler/3`.
  """
  @spec memory_handler() :: (String.t(), map() -> {:ok, map()} | {:error, term()})
  def memory_handler do
    fn
      "impact", %{"style" => style} when style in ["light", "medium", "heavy"] ->
        {:ok, %{"triggered" => true, "style" => style}}

      "impact", %{"style" => style} ->
        {:error, {:invalid_style, style}}

      "notification", %{"type" => type} when type in ["success", "warning", "error"] ->
        {:ok, %{"triggered" => true, "type" => type}}

      "notification", %{"type" => type} ->
        {:error, {:invalid_notification_type, type}}

      "selection", _args ->
        {:ok, %{"triggered" => true}}

      method, _args ->
        {:error, {:unknown_method, method}}
    end
  end
end
