defmodule Vitro.Reconciler do
  @moduledoc """
  Virtual UI tree reconciler producing minimal `Vitro.Protocol` mutation diffs.

  Supports O(1) memoized subtree skipping, O(n) keyed and unkeyed child
  reconciliation with O(n log n) minimal move calculation, selective layout
  dirty-tracking, and recursive cleanup of destroyed subtrees.
  """

  alias Vitro.Node
  alias Vitro.Protocol

  defmodule State do
    @moduledoc """
    Retained node tree and reconciliation metadata for `Vitro.Reconciler`.
    """

    @type node_id :: pos_integer()

    @type node_entry :: %{
            id: node_id(),
            type: Node.node_type(),
            key: term(),
            memo: term(),
            layout: map(),
            visual: map(),
            events: map(),
            parent_id: node_id() | nil,
            children_ids: [node_id()]
          }

    @type t :: %__MODULE__{
            next_id: pos_integer(),
            root_id: node_id() | nil,
            nodes: %{optional(node_id()) => node_entry()},
            event_map: %{optional(node_id()) => map()},
            batch_seq: non_neg_integer()
          }

    defstruct next_id: 1, root_id: nil, nodes: %{}, event_map: %{}, batch_seq: 0
  end

  @text_intrinsic_props [
    :content,
    :font_family,
    :font_size,
    :font_weight,
    :line_height,
    :max_lines
  ]

  @doc """
  Creates a fresh, empty `Vitro.Reconciler.State`.
  """
  @spec new() :: State.t()
  def new, do: %State{}

  @doc """
  Allocates and returns the next monotonic batch sequence ID alongside the
  updated `State`.
  """
  @spec next_batch_id(State.t()) :: {pos_integer(), State.t()}
  def next_batch_id(%State{batch_seq: seq} = state) do
    next_seq = seq + 1
    {next_seq, %{state | batch_seq: next_seq}}
  end

  @doc """
  Reconciles `new_root_node` against `state`, returning
  `{new_state, ops, dirty_layout_ids, event_map}`.
  """
  @spec reconcile(State.t(), Node.t()) ::
          {State.t(), [Protocol.op()], MapSet.t(pos_integer()), map()}
  def reconcile(%State{root_id: nil} = state, %Node{} = new_root) do
    acc = init_acc(state)
    {root_id, acc} = mount_subtree(new_root, nil, acc)

    new_state = %{
      state
      | next_id: acc.next_id,
        root_id: root_id,
        nodes: acc.nodes,
        event_map: acc.event_map
    }

    {new_state, Enum.reverse(acc.ops_rev), acc.dirty, acc.event_map}
  end

  def reconcile(%State{root_id: root_id} = state, %Node{} = new_root) do
    old_root = Map.fetch!(state.nodes, root_id)
    acc = init_acc(state)

    {final_root_id, acc} =
      if old_root.type == new_root.type and old_root.key == new_root.key do
        {root_id, patch_node(root_id, new_root, nil, acc)}
      else
        acc = destroy_subtree(root_id, nil, acc)
        mount_subtree(new_root, nil, acc)
      end

    new_state = %{
      state
      | next_id: acc.next_id,
        root_id: final_root_id,
        nodes: acc.nodes,
        event_map: acc.event_map
    }

    {new_state, Enum.reverse(acc.ops_rev), acc.dirty, acc.event_map}
  end

  # --- Accumulator Helpers ---

  defp init_acc(%State{next_id: next_id, nodes: nodes, event_map: event_map}) do
    %{
      next_id: next_id,
      nodes: nodes,
      event_map: event_map,
      ops_rev: [],
      dirty: MapSet.new()
    }
  end

  defp emit(acc, op), do: %{acc | ops_rev: [op | acc.ops_rev]}

  defp mark_dirty(acc, id), do: %{acc | dirty: MapSet.put(acc.dirty, id)}

  defp put_or_delete_events(event_map, id, events) when map_size(events) == 0 do
    Map.delete(event_map, id)
  end

  defp put_or_delete_events(event_map, id, events) do
    Map.put(event_map, id, events)
  end

  # --- Mount New Subtree ---

  defp mount_subtree(%Node{} = node, parent_id, acc) do
    id = acc.next_id
    acc = %{acc | next_id: id + 1}

    acc = emit(acc, {:create_node, id, node.type})

    acc =
      if map_size(node.visual) > 0 do
        emit(acc, {:update_props, id, node.visual})
      else
        acc
      end

    {children_ids_rev, acc} =
      node.children
      |> Enum.with_index()
      |> Enum.reduce({[], acc}, fn {child_node, idx}, {cids_acc, cur_acc} ->
        {child_id, next_acc} = mount_subtree(child_node, id, cur_acc)
        next_acc = emit(next_acc, {:insert_child, id, child_id, idx})
        {[child_id | cids_acc], next_acc}
      end)

    children_ids = Enum.reverse(children_ids_rev)

    entry = %{
      id: id,
      type: node.type,
      key: node.key,
      memo: node.memo,
      layout: node.layout,
      visual: node.visual,
      events: node.events,
      parent_id: parent_id,
      children_ids: children_ids
    }

    acc = %{
      acc
      | nodes: Map.put(acc.nodes, id, entry),
        event_map: put_or_delete_events(acc.event_map, id, node.events),
        dirty: MapSet.put(acc.dirty, id)
    }

    {id, acc}
  end

  # --- Patch Existing Node ---

  defp patch_node(id, %Node{} = new_node, parent_id, acc) do
    old_entry = Map.fetch!(acc.nodes, id)

    # O(1) memo skip: equal non-nil memo keys with matching node type guarantee the
    # entire subtree is unchanged; only update parent_id if the node was reparented.
    if old_entry.memo != nil and old_entry.memo == new_node.memo and
         old_entry.type == new_node.type do
      if old_entry.parent_id == parent_id do
        acc
      else
        %{acc | nodes: Map.put(acc.nodes, id, %{old_entry | parent_id: parent_id})}
      end
    else
      changed_visual = diff_visual(old_entry.visual, new_node.visual)

      acc =
        if map_size(changed_visual) > 0 do
          emit(acc, {:update_props, id, changed_visual})
        else
          acc
        end

      layout_changed? = old_entry.layout != new_node.layout

      text_intrinsic_changed? =
        old_entry.type == :text and text_intrinsic_changed?(changed_visual)

      events_changed? = old_entry.events != new_node.events

      event_map =
        if events_changed? do
          put_or_delete_events(acc.event_map, id, new_node.events)
        else
          acc.event_map
        end

      acc = %{acc | event_map: event_map}

      {new_children_ids, acc} =
        diff_children(id, old_entry.children_ids, new_node.children, acc)

      children_changed? = old_entry.children_ids != new_children_ids

      acc =
        if layout_changed? or text_intrinsic_changed? or children_changed? do
          mark_dirty(acc, id)
        else
          acc
        end

      if map_size(changed_visual) > 0 or layout_changed? or children_changed? or events_changed? or
           old_entry.memo != new_node.memo or old_entry.parent_id != parent_id do
        updated_entry = %{
          old_entry
          | memo: new_node.memo,
            layout: new_node.layout,
            visual: new_node.visual,
            events: new_node.events,
            parent_id: parent_id,
            children_ids: new_children_ids
        }

        %{acc | nodes: Map.put(acc.nodes, id, updated_entry)}
      else
        acc
      end
    end
  end

  defp diff_visual(old_visual, new_visual) when old_visual == new_visual, do: %{}

  defp diff_visual(old_visual, new_visual) do
    changed =
      Enum.reduce(new_visual, %{}, fn {k, v}, acc ->
        case Map.fetch(old_visual, k) do
          {:ok, ^v} -> acc
          _ -> Map.put(acc, k, v)
        end
      end)

    # Emit nil for removed props so native drivers reset cleared attributes instead
    # of retaining stale values from the previous render.
    Enum.reduce(old_visual, changed, fn {k, old_v}, acc ->
      if not Map.has_key?(new_visual, k) and old_v != nil do
        Map.put(acc, k, nil)
      else
        acc
      end
    end)
  end

  defp text_intrinsic_changed?(changed_visual) when map_size(changed_visual) == 0, do: false

  defp text_intrinsic_changed?(changed_visual) do
    Enum.any?(@text_intrinsic_props, &Map.has_key?(changed_visual, &1))
  end

  # --- O(n) Child Reconciliation ---

  defp diff_children(_parent_id, [], [], acc), do: {[], acc}

  defp diff_children(parent_id, [], new_children, acc) do
    {children_ids_rev, acc} =
      new_children
      |> Enum.with_index()
      |> Enum.reduce({[], acc}, fn {child_node, idx}, {cids_acc, cur_acc} ->
        {child_id, next_acc} = mount_subtree(child_node, parent_id, cur_acc)
        next_acc = emit(next_acc, {:insert_child, parent_id, child_id, idx})
        {[child_id | cids_acc], next_acc}
      end)

    {Enum.reverse(children_ids_rev), acc}
  end

  defp diff_children(parent_id, old_children_ids, [], acc) do
    acc =
      Enum.reduce(old_children_ids, acc, fn old_id, cur_acc ->
        destroy_subtree(old_id, parent_id, cur_acc)
      end)

    {[], acc}
  end

  defp diff_children(parent_id, old_children_ids, new_children, acc) do
    {old_keyed, old_unkeyed} = index_old_children(old_children_ids, acc.nodes)

    {matched_rev, matched_old_ids} =
      match_new_children(new_children, old_keyed, old_unkeyed, acc.nodes)

    matched = Enum.reverse(matched_rev)

    # Remove & destroy unmatched old children first so indices reflect removals.
    {surviving_old_ids_rev, acc} =
      Enum.reduce(old_children_ids, {[], acc}, fn old_id, {surv_acc, cur_acc} ->
        if MapSet.member?(matched_old_ids, old_id) do
          {[old_id | surv_acc], cur_acc}
        else
          {surv_acc, destroy_subtree(old_id, parent_id, cur_acc)}
        end
      end)

    surviving_old_ids = Enum.reverse(surviving_old_ids_rev)

    # Reconcile matched old nodes and mount new nodes.
    {new_children_ids_rev, acc} =
      Enum.reduce(matched, {[], acc}, fn
        {:existing, old_id, new_child}, {cids_acc, cur_acc} ->
          next_acc = patch_node(old_id, new_child, parent_id, cur_acc)
          {[old_id | cids_acc], next_acc}

        {:new, new_child}, {cids_acc, cur_acc} ->
          {new_id, next_acc} = mount_subtree(new_child, parent_id, cur_acc)
          {[new_id | cids_acc], next_acc}
      end)

    new_children_ids = Enum.reverse(new_children_ids_rev)

    # Emit minimal insert_child ops to align surviving_old_ids into new_children_ids.
    acc = emit_child_placements(parent_id, surviving_old_ids, new_children_ids, acc)

    {new_children_ids, acc}
  end

  defp index_old_children(old_children_ids, nodes) do
    old_children_ids
    |> Enum.with_index()
    |> Enum.reduce({%{}, %{}}, fn {old_id, idx}, {keyed, unkeyed} ->
      old_entry = Map.fetch!(nodes, old_id)

      if old_entry.key == nil do
        {keyed, Map.put(unkeyed, idx, old_id)}
      else
        {Map.put_new(keyed, {old_entry.type, old_entry.key}, old_id), unkeyed}
      end
    end)
  end

  defp match_new_children(new_children, old_keyed, old_unkeyed, nodes) do
    new_children
    |> Enum.with_index()
    |> Enum.reduce({[], MapSet.new()}, fn {new_child, idx}, {matched_acc, used} ->
      if new_child.key != nil do
        case Map.get(old_keyed, {new_child.type, new_child.key}) do
          nil ->
            {[{:new, new_child} | matched_acc], used}

          old_id ->
            if MapSet.member?(used, old_id) do
              {[{:new, new_child} | matched_acc], used}
            else
              {[{:existing, old_id, new_child} | matched_acc], MapSet.put(used, old_id)}
            end
        end
      else
        case Map.get(old_unkeyed, idx) do
          nil ->
            {[{:new, new_child} | matched_acc], used}

          old_id ->
            old_entry = Map.fetch!(nodes, old_id)

            if old_entry.type == new_child.type and not MapSet.member?(used, old_id) do
              {[{:existing, old_id, new_child} | matched_acc], MapSet.put(used, old_id)}
            else
              {[{:new, new_child} | matched_acc], used}
            end
        end
      end
    end)
  end

  defp emit_child_placements(_parent_id, same, same, acc), do: acc

  defp emit_child_placements(parent_id, [], new_children_ids, acc) do
    new_children_ids
    |> Enum.with_index()
    |> Enum.reduce(acc, fn {child_id, idx}, cur_acc ->
      emit(cur_acc, {:insert_child, parent_id, child_id, idx})
    end)
  end

  defp emit_child_placements(parent_id, surviving_old_ids, new_children_ids, acc) do
    old_pos =
      surviving_old_ids
      |> Enum.with_index()
      |> Map.new()

    if strictly_increasing_surviving?(new_children_ids, old_pos, -1) do
      # Fast path: no surviving nodes moved; only insert new nodes at their target indices.
      new_children_ids
      |> Enum.with_index()
      |> Enum.reduce(acc, fn {child_id, idx}, cur_acc ->
        if Map.has_key?(old_pos, child_id) do
          cur_acc
        else
          emit(cur_acc, {:insert_child, parent_id, child_id, idx})
        end
      end)
    else
      # General path: keep the O(n log n) Longest Increasing Subsequence (LIS) of
      # surviving children stationary so only moved or newly mounted nodes emit
      # :insert_child ops, minimizing native view reparenting.
      lis = compute_lis_set(new_children_ids, old_pos)
      new_tuple = List.to_tuple(new_children_ids)

      {_final_sim, acc} =
        new_children_ids
        |> Enum.with_index()
        |> Enum.reduce({surviving_old_ids, acc}, fn {child_id, idx}, {sim, cur_acc} ->
          if MapSet.member?(lis, child_id) do
            {sim, cur_acc}
          else
            sim_without =
              if Map.has_key?(old_pos, child_id) do
                List.delete(sim, child_id)
              else
                sim
              end

            insert_at =
              if idx == 0 do
                0
              else
                prev_id = elem(new_tuple, idx - 1)
                find_index!(sim_without, prev_id) + 1
              end

            next_sim = List.insert_at(sim_without, insert_at, child_id)
            next_acc = emit(cur_acc, {:insert_child, parent_id, child_id, insert_at})
            {next_sim, next_acc}
          end
        end)

      acc
    end
  end

  defp strictly_increasing_surviving?([], _old_pos, _prev_pos), do: true

  defp strictly_increasing_surviving?([child_id | rest], old_pos, prev_pos) do
    case Map.fetch(old_pos, child_id) do
      {:ok, pos} ->
        if pos > prev_pos do
          strictly_increasing_surviving?(rest, old_pos, pos)
        else
          false
        end

      :error ->
        strictly_increasing_surviving?(rest, old_pos, prev_pos)
    end
  end

  defp compute_lis_set(new_children_ids, old_pos) do
    {tails, prev, max_len} =
      Enum.reduce(new_children_ids, {%{}, %{}, 0}, fn child_id, {tails, prev, max_len} ->
        case Map.fetch(old_pos, child_id) do
          :error ->
            {tails, prev, max_len}

          {:ok, val} ->
            pos_len = binary_search_tails(tails, 1, max_len, val)

            prev_id =
              if pos_len > 1 do
                elem(Map.fetch!(tails, pos_len - 1), 1)
              else
                nil
              end

            next_tails = Map.put(tails, pos_len, {val, child_id})
            next_prev = Map.put(prev, child_id, prev_id)
            next_max = max(max_len, pos_len)
            {next_tails, next_prev, next_max}
        end
      end)

    if max_len == 0 do
      MapSet.new()
    else
      {_val, last_id} = Map.fetch!(tails, max_len)
      reconstruct_lis(last_id, prev, MapSet.new())
    end
  end

  defp binary_search_tails(_tails, lo, hi, _val) when lo > hi, do: lo

  defp binary_search_tails(tails, lo, hi, val) do
    mid = div(lo + hi, 2)
    {mid_val, _} = Map.fetch!(tails, mid)

    if mid_val >= val do
      binary_search_tails(tails, lo, mid - 1, val)
    else
      binary_search_tails(tails, mid + 1, hi, val)
    end
  end

  defp reconstruct_lis(nil, _prev, set), do: set

  defp reconstruct_lis(id, prev, set) do
    reconstruct_lis(Map.get(prev, id), prev, MapSet.put(set, id))
  end

  defp find_index!(list, target) do
    do_find_index(list, target, 0)
  end

  defp do_find_index([target | _rest], target, idx), do: idx
  defp do_find_index([_ | rest], target, idx), do: do_find_index(rest, target, idx + 1)

  # --- Recursive Subtree Destruction ---

  defp destroy_subtree(id, parent_id, acc) do
    acc =
      if parent_id != nil do
        emit(acc, {:remove_node, parent_id, id})
      else
        acc
      end

    acc = emit(acc, {:destroy_node, id})

    {nodes, event_map} = delete_subtree_entries(id, acc.nodes, acc.event_map)
    %{acc | nodes: nodes, event_map: event_map}
  end

  defp delete_subtree_entries(id, nodes, event_map) do
    case Map.pop(nodes, id) do
      {nil, nodes} ->
        {nodes, Map.delete(event_map, id)}

      {entry, nodes} ->
        event_map = Map.delete(event_map, id)

        Enum.reduce(entry.children_ids, {nodes, event_map}, fn child_id, {n_acc, e_acc} ->
          delete_subtree_entries(child_id, n_acc, e_acc)
        end)
    end
  end
end
