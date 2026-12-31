defmodule Vitro.Runtime.ComponentServer do
  @moduledoc """
  Supervised GenServer hosting a single stateful `Vitro.Component` instance.

  Runs under `Vitro.Runtime`'s `DynamicSupervisor` with `restart: :permanent`.
  On startup (including restarts after a crash), sends
  `{:vitro_component_ready, comp_id, self()}` to the owning runtime so the
  runtime can rebind the PID and heal that component's subtree automatically.
  """

  use GenServer, restart: :permanent

  alias Vitro.Protocol.Event

  @type state :: %{
          module: module(),
          id: term(),
          props: map(),
          state: term(),
          runtime: pid(),
          cached_render: {map(), term(), Vitro.Node.t()} | nil
        }

  ## Client API

  @doc """
  Starts a `Vitro.Runtime.ComponentServer` process.

  ## Options

    * `:module` - Component module implementing `Vitro.Component` (required).
    * `:id` - Unique component identifier within the runtime (required).
    * `:props` - Initial props map (default `%{}`).
    * `:runtime` - Owning `Vitro.Runtime` PID (required).
    * `:name` - Optional GenServer registration name.
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.pop(opts, :name) do
        {nil, rest} -> {[], rest}
        {name, rest} -> {[name: name], rest}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @doc """
  Updates the component's `props` and synchronously returns its rendered `Vitro.Node`.
  """
  @spec render(GenServer.server(), map()) :: Vitro.Node.t()
  def render(server, props \\ %{}) do
    GenServer.call(server, {:render, normalize_props(props)})
  end

  @doc """
  Dispatches a UI event to the component's `handle_event/3` callback and notifies
  the owning runtime that the component is dirty.
  """
  @spec dispatch_event(GenServer.server(), term(), Event.t()) :: :ok
  def dispatch_event(server, event_tag, %Event{} = event) do
    GenServer.call(server, {:dispatch_event, event_tag, event})
  end

  @doc """
  Returns the full internal server state map for inspection and testing.
  """
  @spec get_state(GenServer.server()) :: state()
  def get_state(server) do
    GenServer.call(server, :get_state)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    mod = Keyword.fetch!(opts, :module)
    comp_id = Keyword.fetch!(opts, :id)
    props = opts |> Keyword.get(:props, %{}) |> normalize_props()
    runtime = Keyword.fetch!(opts, :runtime)

    comp_state = mod.init(props)
    # Notify the runtime on every boot (including supervisor crash restarts) so it
    # can rebind the new PID without polling.
    send(runtime, {:vitro_component_ready, comp_id, self()})

    {:ok,
     %{
       module: mod,
       id: comp_id,
       props: props,
       state: comp_state,
       runtime: runtime,
       cached_render: nil
     }}
  end

  @impl GenServer
  def handle_call({:render, props}, _from, srv_state) do
    comp_state = srv_state.state

    # Skip calling mod.render/2 when both props and component state are unchanged.
    case srv_state.cached_render do
      {^props, ^comp_state, cached_tree} ->
        {:reply, cached_tree, %{srv_state | props: props}}

      _ ->
        node = srv_state.module.render(comp_state, props)
        {:reply, node, %{srv_state | props: props, cached_render: {props, comp_state, node}}}
    end
  end

  def handle_call({:dispatch_event, event_tag, event}, _from, srv_state) do
    new_comp_state = srv_state.module.handle_event(event_tag, event, srv_state.state)
    send(srv_state.runtime, {:vitro_component_dirty, srv_state.id})
    # Preserve the cached subtree if the event handler left state unchanged.
    cached_render = if new_comp_state == srv_state.state, do: srv_state.cached_render, else: nil
    {:reply, :ok, %{srv_state | state: new_comp_state, cached_render: cached_render}}
  end

  def handle_call(:get_state, _from, srv_state) do
    {:reply, srv_state, srv_state}
  end

  @impl GenServer
  def handle_info(msg, srv_state) do
    new_comp_state = srv_state.module.handle_info(msg, srv_state.state)
    send(srv_state.runtime, {:vitro_component_dirty, srv_state.id})
    cached_render = if new_comp_state == srv_state.state, do: srv_state.cached_render, else: nil
    {:noreply, %{srv_state | state: new_comp_state, cached_render: cached_render}}
  end

  ## Private Helpers

  defp normalize_props(props) when is_map(props), do: props
  defp normalize_props(props) when is_list(props), do: Map.new(props)
  defp normalize_props(nil), do: %{}
end
