defmodule Vitro.PubSub do
  @moduledoc """
  Ultra-lightweight zero-dependency PubSub built on Elixir's `:duplicate` `Registry`.

  Subscribers are automatically monitored by `Registry` and cleaned up when
  their process exits.
  """

  @doc """
  Returns a supervisor child specification for starting `Vitro.PubSub`.
  """
  @spec child_spec(keyword()) :: Supervisor.child_spec()
  def child_spec(opts \\ []) when is_list(opts) do
    %{
      id: Keyword.get(opts, :name, __MODULE__),
      start: {__MODULE__, :start_link, [opts]},
      type: :supervisor
    }
  end

  @doc """
  Starts a `Vitro.PubSub` registry process.

  ## Options

    * `:name` - Registered atom name for the PubSub instance (default `Vitro.PubSub`).
    * `:partitions` - Number of `Registry` partitions (default `1`).
  """
  @spec start_link(keyword()) :: Supervisor.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    name = Keyword.get(opts, :name, __MODULE__)
    partitions = Keyword.get(opts, :partitions, 1)
    Registry.start_link(keys: :duplicate, name: name, partitions: partitions)
  end

  @doc """
  Subscribes the calling process to `topic` on `pubsub`.
  """
  @spec subscribe(atom(), term()) :: :ok
  def subscribe(pubsub, topic) do
    already_subscribed? =
      pubsub
      |> Registry.lookup(topic)
      |> Enum.any?(fn {pid, _value} -> pid == self() end)

    unless already_subscribed? do
      {:ok, _owner} = Registry.register(pubsub, topic, :ok)
    end

    :ok
  end

  @doc """
  Unsubscribes the calling process from `topic` on `pubsub`.
  """
  @spec unsubscribe(atom(), term()) :: :ok
  def unsubscribe(pubsub, topic) do
    Registry.unregister(pubsub, topic)
  end

  @doc """
  Broadcasts `message` to all processes currently subscribed to `topic`.
  """
  @spec broadcast(atom(), term(), term()) :: :ok
  def broadcast(pubsub, topic, message) do
    Registry.dispatch(pubsub, topic, fn entries ->
      for {pid, _value} <- entries do
        send(pid, message)
      end
    end)
  end
end
