defmodule Vitro.Component do
  @moduledoc """
  Behaviour for stateful, supervised Vitro UI components.

  Each mounted component runs inside its own supervised
  `Vitro.Runtime.ComponentServer` process. If a component crashes, its
  supervisor restarts it and `Vitro.Runtime` automatically heals the
  corresponding subtree without taking down the rest of the application.
  """

  @doc """
  Initializes the component state from its initial `props` map.
  """
  @callback init(props :: map()) :: term()

  @doc """
  Renders the component's `Vitro.Node` subtree for the given `state` and `props`.
  """
  @callback render(state :: term(), props :: map()) :: Vitro.Node.t()

  @doc """
  Handles a UI event routed to this component and returns the updated component state.
  """
  @callback handle_event(
              event_tag :: term(),
              event :: Vitro.Protocol.Event.t(),
              state :: term()
            ) :: term()

  @doc """
  Handles an arbitrary message sent to this component's server process and
  returns the updated component state.
  """
  @callback handle_info(msg :: term(), state :: term()) :: term()

  defmacro __using__(_opts) do
    quote do
      @behaviour Vitro.Component

      @impl Vitro.Component
      def handle_event(_event_tag, _event, state), do: state

      @impl Vitro.Component
      def handle_info(_msg, state), do: state

      defoverridable handle_event: 3, handle_info: 2
    end
  end
end
