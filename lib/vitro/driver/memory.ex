defmodule Vitro.Driver.Memory do
  @moduledoc """
  Pure-Elixir in-memory `Vitro.Driver` implementation for headless testing,
  simulation, and benchmarking.

  Maintains a retained UI node tree, an ordered commit history, and monitored
  event subscribers. Every `apply_batch/2` call executes atomically: if any
  operation in the batch fails an invariant check, the entire batch is rejected
  and the retained state remains unchanged.

  ## Subtree Destruction Semantics

  `destroy_node` detaches the target node from its parent (if attached) and
  recursively destroys the entire subtree rooted at that node so no orphaned
  nodes remain in the retained tree.
  """

  use GenServer

  @behaviour Vitro.Driver

  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer

  @type node_id :: non_neg_integer()

  @type retained_node :: %{
          id: node_id(),
          primitive: atom(),
          props: map(),
          frame: {float(), float(), float(), float()},
          parent: nil | node_id(),
          children: [node_id()]
        }

  @type state :: %__MODULE__{
          nodes: %{optional(node_id()) => retained_node()},
          batch_history: [non_neg_integer()],
          subscribers: %{optional(pid()) => reference()},
          measurer: module(),
          text_cache: nil | GenServer.server()
        }

  defstruct nodes: %{},
            batch_history: [],
            subscribers: %{},
            measurer: MonospaceMeasurer,
            text_cache: nil

  ## Client API

  @doc """
  Starts a `Vitro.Driver.Memory` GenServer.

  ## Options

    * `:name` - Optional GenServer registration name.
    * `:measurer` - Module implementing `Vitro.TextMetrics.Measurer`
      (defaults to `Vitro.TextMetrics.MonospaceMeasurer`).
    * `:text_cache` - Optional `Vitro.TextMetrics.Cache` server (PID or name).
  """
  @spec start_link(keyword()) :: GenServer.on_start()
  def start_link(opts \\ []) when is_list(opts) do
    {gen_opts, init_opts} =
      case Keyword.pop(opts, :name) do
        {nil, rest} -> {[], rest}
        {name, rest} -> {[name: name], rest}
      end

    GenServer.start_link(__MODULE__, init_opts, gen_opts)
  end

  @impl Vitro.Driver
  @spec apply_batch(GenServer.server(), iodata()) :: :ok | {:error, term()}
  def apply_batch(driver, batch_iodata) do
    with {:ok, binary} <- to_binary(batch_iodata) do
      GenServer.call(driver, {:apply_batch, binary})
    end
  end

  @impl Vitro.Driver
  @spec measure_text(GenServer.server(), [Vitro.TextMetrics.Query.t()]) ::
          {:ok, [Vitro.TextMetrics.Result.t()]} | {:error, term()}
  def measure_text(driver, queries) when is_list(queries) do
    GenServer.call(driver, {:measure_text, queries})
  end

  @impl Vitro.Driver
  @spec subscribe(GenServer.server(), pid()) :: :ok
  def subscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:subscribe, pid})
  end

  @doc """
  Unsubscribes `pid` from receiving `{:vitro_event, event}` messages.
  """
  @spec unsubscribe(GenServer.server(), pid()) :: :ok
  def unsubscribe(driver, pid) when is_pid(pid) do
    GenServer.call(driver, {:unsubscribe, pid})
  end

  @doc """
  Simulates an incoming OS event and broadcasts `{:vitro_event, event}` to
  all subscribed processes.

  Accepts either a `%Vitro.Protocol.Event{}` struct or an encoded event binary
  (decoded via `Vitro.Protocol.Event.decode/1`).
  """
  @spec simulate_event(GenServer.server(), Event.t() | binary()) :: :ok | {:error, term()}
  def simulate_event(driver, %Event{} = event) do
    GenServer.call(driver, {:simulate_event, event})
  end

  def simulate_event(driver, binary) when is_binary(binary) do
    case Event.decode(binary) do
      {:ok, %Event{} = event} -> GenServer.call(driver, {:simulate_event, event})
      {:error, _reason} = error -> error
    end
  end

  def simulate_event(_driver, other) do
    {:error, {:invalid_event, other}}
  end

  @doc """
  Returns a snapshot of the retained node map and ordered commit history.
  """
  @spec snapshot(GenServer.server()) :: %{
          nodes: %{optional(node_id()) => retained_node()},
          batch_history: [non_neg_integer()]
        }
  def snapshot(driver) do
    GenServer.call(driver, :snapshot)
  end

  @doc """
  Fetches a single retained node by `node_id`.
  """
  @spec get_node(GenServer.server(), node_id()) :: {:ok, retained_node()} | :error
  def get_node(driver, node_id) do
    GenServer.call(driver, {:get_node, node_id})
  end

  @doc """
  Returns the number of retained nodes currently in the tree.
  """
  @spec node_count(GenServer.server()) :: non_neg_integer()
  def node_count(driver) do
    GenServer.call(driver, :node_count)
  end

  @doc """
  Returns the list of committed batch IDs in commit order.
  """
  @spec batch_history(GenServer.server()) :: [non_neg_integer()]
  def batch_history(driver) do
    GenServer.call(driver, :batch_history)
  end

  @doc """
  Clears all retained nodes and batch history while preserving subscribers and
  measurer configuration.
  """
  @spec reset(GenServer.server()) :: :ok
  def reset(driver) do
    GenServer.call(driver, :reset)
  end

  ## Server Callbacks

  @impl GenServer
  def init(opts) do
    state = %__MODULE__{
      measurer: Keyword.get(opts, :measurer, MonospaceMeasurer),
      text_cache: Keyword.get(opts, :text_cache, nil)
    }

    {:ok, state}
  end

  @impl GenServer
  def handle_call({:apply_batch, binary}, _from, state) do
    # Apply the full batch against a copy of state.nodes so any mid-batch
    # invariant error leaves the retained tree and commit history untouched.
    with {:ok, ops} <- Protocol.decode_batch(binary),
         {:ok, new_nodes, commits_rev} <- apply_ops(ops, state.nodes) do
      new_history =
        case commits_rev do
          [] -> state.batch_history
          _ -> state.batch_history ++ Enum.reverse(commits_rev)
        end

      {:reply, :ok, %{state | nodes: new_nodes, batch_history: new_history}}
    else
      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  def handle_call({:measure_text, queries}, _from, state) do
    results =
      case state.text_cache do
        nil -> state.measurer.measure_batch(queries)
        cache -> Cache.measure_batch(cache, queries)
      end

    {:reply, {:ok, results}, state}
  end

  def handle_call({:subscribe, pid}, _from, state) do
    if Map.has_key?(state.subscribers, pid) do
      {:reply, :ok, state}
    else
      ref = Process.monitor(pid)
      {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, pid, ref)}}
    end
  end

  def handle_call({:unsubscribe, pid}, _from, state) do
    case Map.pop(state.subscribers, pid) do
      {nil, _subscribers} ->
        {:reply, :ok, state}

      {ref, subscribers} ->
        Process.demonitor(ref, [:flush])
        {:reply, :ok, %{state | subscribers: subscribers}}
    end
  end

  def handle_call({:simulate_event, event}, _from, state) do
    msg = {:vitro_event, event}

    Enum.each(state.subscribers, fn {pid, _ref} ->
      send(pid, msg)
    end)

    {:reply, :ok, state}
  end

  def handle_call(:snapshot, _from, state) do
    {:reply, %{nodes: state.nodes, batch_history: state.batch_history}, state}
  end

  def handle_call({:get_node, node_id}, _from, state) do
    {:reply, Map.fetch(state.nodes, node_id), state}
  end

  def handle_call(:node_count, _from, state) do
    {:reply, map_size(state.nodes), state}
  end

  def handle_call(:batch_history, _from, state) do
    {:reply, state.batch_history, state}
  end

  def handle_call(:reset, _from, state) do
    {:reply, :ok, %{state | nodes: %{}, batch_history: []}}
  end

  @impl GenServer
  def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
    case Map.get(state.subscribers, pid) do
      ^ref ->
        {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}

      _other ->
        {:noreply, state}
    end
  end

  ## Private Helpers

  defp to_binary(binary) when is_binary(binary), do: {:ok, binary}

  defp to_binary(iodata) when is_list(iodata) do
    {:ok, IO.iodata_to_binary(iodata)}
  rescue
    ArgumentError -> {:error, :invalid_iodata}
  end

  defp to_binary(_other), do: {:error, :invalid_iodata}

  defp apply_ops(ops, initial_nodes) do
    apply_ops_loop(ops, initial_nodes, [])
  end

  defp apply_ops_loop([], nodes, commits_rev) do
    {:ok, nodes, commits_rev}
  end

  defp apply_ops_loop([op | rest], nodes, commits_rev) do
    case apply_op(op, nodes, commits_rev) do
      {:ok, next_nodes, next_commits_rev} ->
        apply_ops_loop(rest, next_nodes, next_commits_rev)

      {:error, _reason} = error ->
        error
    end
  end

  defp apply_op({:create_node, id, primitive}, nodes, commits_rev) do
    if Map.has_key?(nodes, id) do
      {:error, {:duplicate_node, id}}
    else
      node = %{
        id: id,
        primitive: primitive,
        props: %{},
        frame: {0.0, 0.0, 0.0, 0.0},
        parent: nil,
        children: []
      }

      {:ok, Map.put(nodes, id, node), commits_rev}
    end
  end

  defp apply_op({:update_props, id, props}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        new_props = normalize_props(props)

        merged_props =
          if map_size(node.props) == 0 do
            new_props
          else
            Map.merge(node.props, new_props)
          end

        {:ok, Map.put(nodes, id, %{node | props: merged_props}), commits_rev}

      :error ->
        {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:set_frame, id, x, y, w, h}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        updated = %{node | frame: {x * 1.0, y * 1.0, w * 1.0, h * 1.0}}
        {:ok, Map.put(nodes, id, updated), commits_rev}

      :error ->
        {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:insert_child, parent_id, child_id, index}, nodes, commits_rev) do
    # Enforce single-parent tree acyclicity before reparenting.
    with {:ok, parent} <- fetch_node(nodes, parent_id),
         {:ok, child} <- fetch_node(nodes, child_id),
         :ok <- check_no_cycle(nodes, parent_id, child) do
      {nodes, parent, child} =
        case child.parent do
          nil ->
            {nodes, parent, child}

          _old_parent_id ->
            updated_nodes = detach_from_parent(nodes, child)

            {updated_nodes, Map.fetch!(updated_nodes, parent_id),
             Map.fetch!(updated_nodes, child_id)}
        end

      new_children = insert_at_clamped(parent.children, index, child_id)

      nodes =
        nodes
        |> Map.put(parent_id, %{parent | children: new_children})
        |> Map.put(child_id, %{child | parent: parent_id})

      {:ok, nodes, commits_rev}
    end
  end

  defp apply_op({:remove_node, parent_id, child_id}, nodes, commits_rev) do
    with {:ok, parent} <- fetch_node(nodes, parent_id),
         {:ok, child} <- fetch_node(nodes, child_id) do
      if child.parent == parent_id do
        nodes =
          nodes
          |> Map.put(parent_id, %{parent | children: List.delete(parent.children, child_id)})
          |> Map.put(child_id, %{child | parent: nil})

        {:ok, nodes, commits_rev}
      else
        {:error, {:not_a_child, parent_id, child_id}}
      end
    end
  end

  defp apply_op({:destroy_node, id}, nodes, commits_rev) do
    case Map.fetch(nodes, id) do
      {:ok, node} ->
        # Detach from parent before removing the subtree so no dangling child ID remains.
        nodes =
          nodes
          |> detach_from_parent(node)
          |> destroy_subtree(id)

        {:ok, nodes, commits_rev}

      :error ->
        {:error, {:unknown_node, id}}
    end
  end

  defp apply_op({:commit_batch, batch_id}, nodes, commits_rev) do
    {:ok, nodes, [batch_id | commits_rev]}
  end

  defp apply_op(other, _nodes, _commits_rev) do
    {:error, {:unknown_op, other}}
  end

  defp fetch_node(nodes, id) do
    case Map.fetch(nodes, id) do
      {:ok, _node} = ok -> ok
      :error -> {:error, {:unknown_node, id}}
    end
  end

  defp normalize_props(props) when is_map(props), do: props
  defp normalize_props(props) when is_list(props), do: Map.new(props)

  defp insert_at_clamped(list, index, elem) when index <= 0, do: [elem | list]
  defp insert_at_clamped([], _index, elem), do: [elem]

  defp insert_at_clamped([head | tail], index, elem) do
    [head | insert_at_clamped(tail, index - 1, elem)]
  end

  defp check_no_cycle(_nodes, id, %{id: id}), do: {:error, {:cycle_detected, id, id}}
  defp check_no_cycle(_nodes, _parent_id, %{children: []}), do: :ok

  defp check_no_cycle(nodes, parent_id, %{id: child_id}) do
    if ancestor?(nodes, parent_id, child_id) do
      {:error, {:cycle_detected, parent_id, child_id}}
    else
      :ok
    end
  end

  defp ancestor?(nodes, current_id, candidate_ancestor_id) do
    case Map.get(nodes, current_id) do
      nil ->
        false

      %{parent: nil} ->
        false

      %{parent: ^candidate_ancestor_id} ->
        true

      %{parent: parent_id} ->
        ancestor?(nodes, parent_id, candidate_ancestor_id)
    end
  end

  defp detach_from_parent(nodes, %{parent: nil}), do: nodes

  defp detach_from_parent(nodes, %{id: child_id, parent: old_parent_id} = child) do
    nodes =
      case Map.fetch(nodes, old_parent_id) do
        {:ok, old_parent} ->
          updated_parent = %{old_parent | children: List.delete(old_parent.children, child_id)}
          Map.put(nodes, old_parent_id, updated_parent)

        :error ->
          nodes
      end

    Map.put(nodes, child_id, %{child | parent: nil})
  end

  defp destroy_subtree(nodes, id) do
    case Map.pop(nodes, id) do
      {nil, nodes} ->
        nodes

      {node, nodes} ->
        Enum.reduce(node.children, nodes, fn child_id, acc ->
          destroy_subtree(acc, child_id)
        end)
    end
  end
end
