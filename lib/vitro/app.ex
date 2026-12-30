defmodule Vitro.App do
  @moduledoc """
  Behaviour for root Vitro applications.

  A Vitro application manages top-level UI state, renders a tree of
  `Vitro.Node` structs, and responds to UI events and arbitrary BEAM messages.

  ## Example

      defmodule MyApp do
        use Vitro.App

        @impl true
        def init(_opts), do: %{count: 0}

        @impl true
        def render(state) do
          Vitro.Node.window([title: "Counter"], [
            Vitro.Node.text("Count: \#{state.count}", on_click: :increment)
          ])
        end

        @impl true
        def handle_event(:increment, _event, state) do
          %{state | count: state.count + 1}
        end
      end
  """

  @doc """
  Initializes the application state from startup options.
  """
  @callback init(opts :: keyword()) :: term()

  @doc """
  Renders the root `Vitro.Node` tree for the current application state.
  """
  @callback render(state :: term()) :: Vitro.Node.t()

  @doc """
  Handles a dispatched UI event identified by `event_tag` and returns the
  updated application state.
  """
  @callback handle_event(
              event_tag :: term(),
              event :: Vitro.Protocol.Event.t(),
              state :: term()
            ) :: term()

  @doc """
  Handles an arbitrary message delivered to the application process and returns
  the updated application state.
  """
  @callback handle_info(msg :: term(), state :: term()) :: term()

  defmacro __using__(_opts) do
    quote do
      @behaviour Vitro.App

      @impl Vitro.App
      def handle_event(_event_tag, _event, state), do: state

      @impl Vitro.App
      def handle_info(_msg, state), do: state

      defoverridable handle_event: 3, handle_info: 2
    end
  end
end
