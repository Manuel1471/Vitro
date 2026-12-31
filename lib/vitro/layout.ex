defmodule Vitro.Layout do
  @moduledoc """
  Pure Elixir incremental Flexbox layout engine for `Vitro`.

  Supports `:column` and `:row` flex containers, padding/margin, gaps,
  `flex_grow`/`flex_shrink`, `justify`, `align`, `min`/`max` clamping,
  percentage dimensions, `:absolute` positioning, `:text` intrinsic
  measurement via `Vitro.TextMetrics`, and O(1) dirty-ancestor subtree
  skipping and shifting.
  """

  require Record

  alias Vitro.Layout.Box
  alias Vitro.Layout.Style
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer
  alias Vitro.TextMetrics.Query

  Record.defrecordp(:flex_item, [
    :id,
    :base_main,
    :base_cross,
    :min_main,
    :max_main,
    :min_cross,
    :max_cross,
    :m_main_start,
    :m_main_end,
    :m_cross_start,
    :m_cross_end,
    :cross_spec,
    :grow,
    :shrink
  ])

  defmodule State do
    @moduledoc """
    Persistent layout state across frames for incremental dirty skipping.
    """

    defstruct frames: %{}, constraints: %{}, intrinsic: %{}, styles: %{}

    @type t :: %__MODULE__{
            frames: %{optional(term()) => Box.t()},
            constraints: %{optional(term()) => {float(), float()}},
            intrinsic: %{optional(term()) => {tuple(), float(), float()}},
            styles: %{optional(term()) => {map() | Style.t() | nil, Style.t()}}
          }
  end

  @type node_id :: term()
  @type changed_frame :: {node_id(), Box.t()}
  @type frame_op :: {:set_frame, node_id(), float(), float(), float(), float()}

  @doc """
  Creates an empty `Vitro.Layout.State`.
  """
  @spec new() :: State.t()
  def new, do: %State{}

  @doc """
  Computes incremental Flexbox layout for the tree rooted at `root_id`.

  Returns `{new_state, changed_frames}` where `changed_frames` contains only
  nodes whose `%Vitro.Layout.Box{}` changed compared to `layout_state.frames`.
  """
  @spec compute(State.t(), map(), node_id() | nil, Keyword.t()) ::
          {State.t(), [changed_frame()]}
  def compute(layout_state, nodes_map, root_id, opts \\ [])

  def compute(%State{} = state, _nodes_map, nil, _opts) do
    {%{state | frames: %{}, constraints: %{}, intrinsic: %{}, styles: %{}}, []}
  end

  def compute(%State{} = state, nodes_map, root_id, opts) when is_map(nodes_map) do
    {vw_raw, vh_raw} = Keyword.get(opts, :viewport, {800.0, 600.0})
    vw = vw_raw * 1.0
    vh = vh_raw * 1.0
    dirty_ids = Keyword.get(opts, :dirty_ids, :all)

    cond do
      not Map.has_key?(nodes_map, root_id) ->
        {%{state | frames: %{}, constraints: %{}, intrinsic: %{}, styles: %{}}, []}

      empty_dirty_hit?(state, root_id, vw, vh, dirty_ids) ->
        {state, []}

      true ->
        dirty_ancestors = build_dirty_ancestors(dirty_ids, nodes_map)
        text_cache = Keyword.get(opts, :text_cache)
        measurer = Keyword.get(opts, :measurer, MonospaceMeasurer)

        ctx = %{
          nodes: nodes_map,
          dirty: dirty_ancestors,
          prev_frames: state.frames,
          prev_constraints: state.constraints,
          text_cache: text_cache,
          measurer: measurer,
          premeasured: %{}
        }

        premeasured = prewarm_text_metrics(root_id, vw, vh, ctx, state)
        ctx = %{ctx | premeasured: premeasured}

        acc = %{
          frames: state.frames,
          constraints: state.constraints,
          intrinsic: state.intrinsic,
          styles: state.styles,
          changed: []
        }

        acc = layout_node(root_id, 0.0, 0.0, vw, vh, true, ctx, acc)
        {frames, constraints, intrinsic, styles} = prune_destroyed(acc, nodes_map)

        new_state = %State{
          frames: frames,
          constraints: constraints,
          intrinsic: intrinsic,
          styles: styles
        }

        {new_state, :lists.reverse(acc.changed)}
    end
  end

  @doc """
  Converts `changed_frames` into `Vitro.Protocol` `:set_frame` operation tuples.
  """
  @spec to_frame_ops([changed_frame()]) :: [frame_op()]
  def to_frame_ops(changed_frames) when is_list(changed_frames) do
    do_to_frame_ops(changed_frames)
  end

  defp do_to_frame_ops([]), do: []

  defp do_to_frame_ops([{node_id, %Box{x: x, y: y, width: w, height: h}} | rest]) do
    [{:set_frame, node_id, x, y, w, h} | do_to_frame_ops(rest)]
  end

  ## Style Cache & Dirty Ancestor Tracking

  defp get_cached_style(id, node, styles) do
    raw = Map.get(node, :layout)

    case Map.get(styles, id) do
      {cached_raw, style} when raw == cached_raw -> style
      _ -> Style.from_map(raw)
    end
  end

  ## Single-Batch TextMetrics Pre-warming

  defp prewarm_text_metrics(_root_id, _vw, _vh, %{text_cache: nil, measurer: nil}, _state),
    do: %{}

  # Collect all uncached dirty :text queries across the tree up front so they can
  # be measured in a single NIF/driver batch instead of per-node FFI round-trips.
  defp prewarm_text_metrics(root_id, vw, vh, ctx, state) do
    if skip_prewarm?(root_id, vw, vh, ctx, state) do
      %{}
    else
      {queries_rev, _seen} =
        collect_dirty_text_queries(root_id, vw, vh, vw, vh, true, ctx, state, [], MapSet.new())

      case :lists.reverse(queries_rev) do
        [] ->
          %{}

        queries ->
          results =
            if ctx.text_cache do
              Cache.measure_batch(ctx.text_cache, queries)
            else
              ctx.measurer.measure_batch(queries)
            end

          build_premeasured_map(queries, results, %{})
      end
    end
  end

  # O(1) skip when the root constraint is unchanged and no dirty node is :text.
  defp skip_prewarm?(root_id, vw, vh, %{dirty: %MapSet{} = dirty, nodes: nodes}, state) do
    Map.get(state.constraints, root_id) == {vw, vh} and
      not Enum.any?(dirty, fn id ->
        case Map.get(nodes, id) do
          %{type: :text} -> true
          _ -> false
        end
      end)
  end

  defp skip_prewarm?(_root_id, _vw, _vh, _ctx, _state), do: false

  defp build_premeasured_map([], [], acc), do: acc

  defp build_premeasured_map([query | rest_q], [result | rest_r], acc) do
    build_premeasured_map(rest_q, rest_r, Map.put(acc, query, result))
  end

  defp collect_dirty_text_queries(
         id,
         ref_w,
         ref_h,
         avail_w,
         avail_h,
         is_root,
         ctx,
         state,
         queries_rev,
         seen
       ) do
    is_dirty = ctx.dirty == :all or MapSet.member?(ctx.dirty, id)

    if not is_dirty and Map.get(ctx.prev_constraints, id) == {avail_w, avail_h} and
         Map.has_key?(ctx.prev_frames, id) do
      {queries_rev, seen}
    else
      case Map.get(ctx.nodes, id) do
        nil ->
          {queries_rev, seen}

        node ->
          style = get_cached_style(id, node, state.styles)
          node_type = Map.get(node, :type)

          cond do
            node_type == :text ->
              w_spec = resolve_explicit_dim(style.width, ref_w)
              h_spec = resolve_explicit_dim(style.height, ref_h)
              cache_key = {ref_w, ref_h, avail_w, avail_h}

              cond do
                is_number(w_spec) and is_number(h_spec) ->
                  {queries_rev, seen}

                not is_dirty and match?({^cache_key, _, _}, Map.get(state.intrinsic, id)) ->
                  {queries_rev, seen}

                true ->
                  text_max_w =
                    if is_number(w_spec) do
                      clamp_dim(w_spec, style.min_width, style.max_width)
                    else
                      min_max_dim(avail_w, style.max_width)
                    end

                  query = build_text_query(Map.get(node, :visual, %{}), text_max_w)

                  if MapSet.member?(seen, query) do
                    {queries_rev, seen}
                  else
                    {[query | queries_rev], MapSet.put(seen, query)}
                  end
              end

            true ->
              children_ids = Map.get(node, :children_ids, [])

              if children_ids == [] do
                {queries_rev, seen}
              else
                w_spec =
                  if is_root and node_type == :window and style.width == :auto do
                    ref_w
                  else
                    resolve_explicit_dim(style.width, ref_w)
                  end

                h_spec =
                  if is_root and node_type == :window and style.height == :auto do
                    ref_h
                  else
                    resolve_explicit_dim(style.height, ref_h)
                  end

                box_w =
                  if is_number(w_spec) do
                    clamp_dim(w_spec, style.min_width, style.max_width)
                  else
                    avail_w
                  end

                box_h =
                  if is_number(h_spec) do
                    clamp_dim(h_spec, style.min_height, style.max_height)
                  else
                    avail_h
                  end

                {pt, pr, pb, pl} = style.padding

                content_w =
                  if is_number(w_spec) do
                    max(0.0, box_w - pl - pr)
                  else
                    subtract_padding(avail_w, pl + pr, style.max_width)
                  end

                content_h =
                  if is_number(h_spec) do
                    max(0.0, box_h - pt - pb)
                  else
                    subtract_padding(avail_h, pt + pb, style.max_height)
                  end

                collect_children_queries(
                  children_ids,
                  box_w,
                  box_h,
                  content_w,
                  content_h,
                  ctx,
                  state,
                  queries_rev,
                  seen
                )
              end
          end
      end
    end
  end

  defp collect_children_queries(
         [],
         _box_w,
         _box_h,
         _content_w,
         _content_h,
         _ctx,
         _state,
         queries_rev,
         seen
       ) do
    {queries_rev, seen}
  end

  defp collect_children_queries(
         [child_id | rest],
         box_w,
         box_h,
         content_w,
         content_h,
         ctx,
         state,
         queries_rev,
         seen
       ) do
    {queries_rev, seen} =
      case Map.get(ctx.nodes, child_id) do
        nil ->
          {queries_rev, seen}

        child_node ->
          c_style = get_cached_style(child_id, child_node, state.styles)
          {mt, mr, mb, ml} = c_style.margin

          {c_ref_w, c_ref_h, c_avail_w, c_avail_h} =
            if c_style.position == :absolute do
              c_w_spec = resolve_explicit_dim(c_style.width, box_w)
              c_h_spec = resolve_explicit_dim(c_style.height, box_h)

              aw =
                if c_w_spec == :auto and c_style.left != nil and c_style.right != nil do
                  max(0.0, box_w - c_style.left - c_style.right - ml - mr)
                else
                  subtract_dim(box_w, ml + mr)
                end

              ah =
                if c_h_spec == :auto and c_style.top != nil and c_style.bottom != nil do
                  max(0.0, box_h - c_style.top - c_style.bottom - mt - mb)
                else
                  subtract_dim(box_h, mt + mb)
                end

              {box_w, box_h, aw, ah}
            else
              {content_w, content_h, subtract_dim(content_w, ml + mr),
               subtract_dim(content_h, mt + mb)}
            end

          collect_dirty_text_queries(
            child_id,
            c_ref_w,
            c_ref_h,
            c_avail_w,
            c_avail_h,
            false,
            ctx,
            state,
            queries_rev,
            seen
          )
      end

    collect_children_queries(
      rest,
      box_w,
      box_h,
      content_w,
      content_h,
      ctx,
      state,
      queries_rev,
      seen
    )
  end

  defp build_text_query(visual, max_width) do
    text =
      case Map.get(visual, :content) do
        nil -> ""
        s when is_binary(s) -> s
        other -> to_string(other)
      end

    font_family = Map.get(visual, :font_family) || "system"
    font_size = (Map.get(visual, :font_size) || 14.0) * 1.0
    font_weight = Map.get(visual, :font_weight) || :regular
    line_height = (Map.get(visual, :line_height) || 1.2) * 1.0

    normalized_max_w =
      case max_width do
        :infinity -> :infinity
        n when is_number(n) -> max(0.0, n * 1.0)
      end

    %Query{
      text: text,
      font_family: font_family,
      font_size: font_size,
      font_weight: font_weight,
      max_width: normalized_max_w,
      line_height: line_height
    }
  end

  defp get_style(id, node, acc) do
    raw = Map.get(node, :layout)

    case Map.get(acc.styles, id) do
      {cached_raw, style} when raw == cached_raw ->
        {style, acc}

      _ ->
        style = Style.from_map(raw)
        {style, %{acc | styles: Map.put(acc.styles, id, {raw, style})}}
    end
  end

  defp empty_dirty_hit?(state, root_id, vw, vh, %MapSet{} = dirty_ids) do
    MapSet.size(dirty_ids) == 0 and
      Map.get(state.constraints, root_id) == {vw, vh} and
      Map.has_key?(state.frames, root_id)
  end

  defp empty_dirty_hit?(_state, _root_id, _vw, _vh, _dirty_ids), do: false

  # Propagate dirty marks up to the root so layout only descends into branches that
  # contain a dirty node or received updated parent constraints.
  defp build_dirty_ancestors(:all, _nodes_map), do: :all

  defp build_dirty_ancestors(%MapSet{} = dirty_ids, nodes_map) do
    Enum.reduce(dirty_ids, MapSet.new(), fn id, acc ->
      walk_ancestors(id, nodes_map, acc)
    end)
  end

  defp walk_ancestors(nil, _nodes_map, acc), do: acc

  defp walk_ancestors(id, nodes_map, acc) do
    if MapSet.member?(acc, id) do
      acc
    else
      case Map.get(nodes_map, id) do
        nil -> acc
        %{parent_id: parent_id} -> walk_ancestors(parent_id, nodes_map, MapSet.put(acc, id))
        _ -> MapSet.put(acc, id)
      end
    end
  end

  defp prune_destroyed(
         %{frames: frames, constraints: constraints, intrinsic: intrinsic, styles: styles},
         nodes_map
       ) do
    if map_size(frames) > map_size(nodes_map) do
      {
        :maps.filter(fn id, _ -> Map.has_key?(nodes_map, id) end, frames),
        :maps.filter(fn id, _ -> Map.has_key?(nodes_map, id) end, constraints),
        :maps.filter(fn id, _ -> Map.has_key?(nodes_map, id) end, intrinsic),
        :maps.filter(fn id, _ -> Map.has_key?(nodes_map, id) end, styles)
      }
    else
      {frames, constraints, intrinsic, styles}
    end
  end

  ## Traversal & O(1) skip/shift

  # Clean subtrees with matching constraints either skip entirely in O(1) or, when
  # only (x, y) shifted due to an earlier sibling resizing, translate cached frames.
  defp layout_node(id, x, y, avail_w, avail_h, is_root, ctx, acc) do
    is_dirty = ctx.dirty == :all or MapSet.member?(ctx.dirty, id)

    if not is_dirty do
      constraint = {avail_w, avail_h}

      if Map.get(ctx.prev_constraints, id) == constraint do
        case Map.get(ctx.prev_frames, id) do
          %Box{x: px, y: py} when px == x and py == y ->
            acc

          %Box{x: px, y: py} ->
            shift_subtree(id, x - px, y - py, ctx, acc)

          nil ->
            do_layout_node(id, x, y, avail_w, avail_h, is_root, ctx, acc)
        end
      else
        do_layout_node(id, x, y, avail_w, avail_h, is_root, ctx, acc)
      end
    else
      do_layout_node(id, x, y, avail_w, avail_h, is_root, ctx, acc)
    end
  end

  defp do_layout_node(id, x, y, avail_w, avail_h, is_root, ctx, acc) do
    case Map.get(ctx.nodes, id) do
      nil ->
        acc

      node ->
        {style, acc} = get_style(id, node, acc)

        {box_w, box_h, acc} =
          if is_root do
            resolve_root_size(id, node, style, avail_w, avail_h, ctx, acc)
          else
            {avail_w, avail_h, acc}
          end

        new_box = Box.new(x, y, box_w, box_h)
        prev_box = Map.get(ctx.prev_frames, id)

        changed =
          if Box.equal?(prev_box, new_box) do
            acc.changed
          else
            [{id, new_box} | acc.changed]
          end

        acc = %{
          acc
          | frames: Map.put(acc.frames, id, new_box),
            constraints: Map.put(acc.constraints, id, {avail_w, avail_h}),
            changed: changed
        }

        layout_children(node, style, x, y, box_w, box_h, ctx, acc)
    end
  end

  defp shift_subtree(id, dx, dy, ctx, acc) do
    case Map.get(ctx.prev_frames, id) do
      nil ->
        acc

      %Box{x: bx, y: by, width: bw, height: bh} ->
        shifted = %Box{x: bx + dx, y: by + dy, width: bw, height: bh}

        acc = %{
          acc
          | frames: Map.put(acc.frames, id, shifted),
            changed: [{id, shifted} | acc.changed]
        }

        case Map.get(ctx.nodes, id) do
          %{children_ids: children_ids} when is_list(children_ids) and children_ids != [] ->
            shift_children(children_ids, dx, dy, ctx, acc)

          _ ->
            acc
        end
    end
  end

  defp shift_children([], _dx, _dy, _ctx, acc), do: acc

  defp shift_children([child_id | rest], dx, dy, ctx, acc) do
    acc = shift_subtree(child_id, dx, dy, ctx, acc)
    shift_children(rest, dx, dy, ctx, acc)
  end

  defp resolve_root_size(id, node, style, vw, vh, ctx, acc) do
    w_spec =
      if Map.get(node, :type) == :window and style.width == :auto do
        vw
      else
        resolve_explicit_dim(style.width, vw)
      end

    h_spec =
      if Map.get(node, :type) == :window and style.height == :auto do
        vh
      else
        resolve_explicit_dim(style.height, vh)
      end

    if w_spec == :auto or h_spec == :auto do
      {mw, mh, acc} = measure_node(id, vw, vh, vw, vh, ctx, acc)

      box_w =
        if w_spec == :auto, do: mw, else: clamp_dim(w_spec, style.min_width, style.max_width)

      box_h =
        if h_spec == :auto, do: mh, else: clamp_dim(h_spec, style.min_height, style.max_height)

      {box_w, box_h, acc}
    else
      {
        clamp_dim(w_spec, style.min_width, style.max_width),
        clamp_dim(h_spec, style.min_height, style.max_height),
        acc
      }
    end
  end

  ## Intrinsic measurement

  defp measure_node(id, ref_w, ref_h, avail_w, avail_h, ctx, acc) do
    cache_key = {ref_w, ref_h, avail_w, avail_h}
    is_dirty = ctx.dirty == :all or MapSet.member?(ctx.dirty, id)

    if not is_dirty do
      case Map.get(acc.intrinsic, id) do
        {cached_key, cached_w, cached_h} when cached_key == cache_key ->
          {cached_w, cached_h, acc}

        _ ->
          do_measure_node(id, ref_w, ref_h, avail_w, avail_h, cache_key, ctx, acc)
      end
    else
      do_measure_node(id, ref_w, ref_h, avail_w, avail_h, cache_key, ctx, acc)
    end
  end

  defp do_measure_node(id, ref_w, ref_h, avail_w, avail_h, cache_key, ctx, acc) do
    case Map.get(ctx.nodes, id) do
      nil ->
        {0.0, 0.0, acc}

      node ->
        {style, acc} = get_style(id, node, acc)

        {w, h, acc} =
          compute_intrinsic_size(node, style, ref_w, ref_h, avail_w, avail_h, ctx, acc)

        acc = %{acc | intrinsic: Map.put(acc.intrinsic, id, {cache_key, w, h})}
        {w, h, acc}
    end
  end

  defp compute_intrinsic_size(node, style, ref_w, ref_h, avail_w, avail_h, ctx, acc) do
    w_spec = resolve_explicit_dim(style.width, ref_w)
    h_spec = resolve_explicit_dim(style.height, ref_h)

    cond do
      is_number(w_spec) and is_number(h_spec) ->
        {
          clamp_dim(w_spec, style.min_width, style.max_width),
          clamp_dim(h_spec, style.min_height, style.max_height),
          acc
        }

      Map.get(node, :type) == :text ->
        text_max_w =
          if is_number(w_spec) do
            clamp_dim(w_spec, style.min_width, style.max_width)
          else
            min_max_dim(avail_w, style.max_width)
          end

        {tw, th} = measure_text(Map.get(node, :visual, %{}), text_max_w, ctx)
        raw_w = if is_number(w_spec), do: w_spec, else: tw
        raw_h = if is_number(h_spec), do: h_spec, else: th

        {
          clamp_dim(raw_w, style.min_width, style.max_width),
          clamp_dim(raw_h, style.min_height, style.max_height),
          acc
        }

      true ->
        {pt, pr, pb, pl} = style.padding

        inner_w =
          if is_number(w_spec) do
            max(0.0, clamp_dim(w_spec, style.min_width, style.max_width) - pl - pr)
          else
            subtract_padding(avail_w, pl + pr, style.max_width)
          end

        inner_h =
          if is_number(h_spec) do
            max(0.0, clamp_dim(h_spec, style.min_height, style.max_height) - pt - pb)
          else
            subtract_padding(avail_h, pt + pb, style.max_height)
          end

        {content_w, content_h, acc} =
          measure_children_intrinsic(node, style, inner_w, inner_h, ctx, acc)

        raw_w = if is_number(w_spec), do: w_spec, else: content_w + pl + pr
        raw_h = if is_number(h_spec), do: h_spec, else: content_h + pt + pb

        {
          clamp_dim(raw_w, style.min_width, style.max_width),
          clamp_dim(raw_h, style.min_height, style.max_height),
          acc
        }
    end
  end

  defp measure_children_intrinsic(node, style, inner_w, inner_h, ctx, acc) do
    children_ids = Map.get(node, :children_ids, [])

    if children_ids == [] do
      {0.0, 0.0, acc}
    else
      is_row = style.direction == :row

      {flow_count, main_sum, cross_max, acc} =
        measure_children_loop(children_ids, is_row, inner_w, inner_h, ctx, 0, 0.0, 0.0, acc)

      total_gap = if flow_count > 1, do: style.gap * (flow_count - 1), else: 0.0

      if is_row do
        {main_sum + total_gap, cross_max, acc}
      else
        {cross_max, main_sum + total_gap, acc}
      end
    end
  end

  defp measure_children_loop(
         [],
         _is_row,
         _inner_w,
         _inner_h,
         _ctx,
         cnt,
         m_sum,
         c_max,
         acc
       ) do
    {cnt, m_sum, c_max, acc}
  end

  defp measure_children_loop(
         [child_id | rest],
         is_row,
         inner_w,
         inner_h,
         ctx,
         cnt,
         m_sum,
         c_max,
         acc
       ) do
    case Map.get(ctx.nodes, child_id) do
      nil ->
        measure_children_loop(rest, is_row, inner_w, inner_h, ctx, cnt, m_sum, c_max, acc)

      child_node ->
        {c_style, acc} = get_style(child_id, child_node, acc)

        if c_style.position == :absolute do
          measure_children_loop(rest, is_row, inner_w, inner_h, ctx, cnt, m_sum, c_max, acc)
        else
          {mt, mr, mb, ml} = c_style.margin
          c_avail_w = subtract_dim(inner_w, ml + mr)
          c_avail_h = subtract_dim(inner_h, mt + mb)

          {cw, ch, acc} =
            measure_node(child_id, inner_w, inner_h, c_avail_w, c_avail_h, ctx, acc)

          outer_w = ml + cw + mr
          outer_h = mt + ch + mb

          if is_row do
            measure_children_loop(
              rest,
              true,
              inner_w,
              inner_h,
              ctx,
              cnt + 1,
              m_sum + outer_w,
              max(c_max, outer_h),
              acc
            )
          else
            measure_children_loop(
              rest,
              false,
              inner_w,
              inner_h,
              ctx,
              cnt + 1,
              m_sum + outer_h,
              max(c_max, outer_w),
              acc
            )
          end
        end
    end
  end

  defp measure_text(visual, max_width, ctx) do
    query = build_text_query(visual, max_width)

    result =
      case Map.fetch(ctx.premeasured, query) do
        {:ok, pre_res} ->
          pre_res

        :error ->
          if ctx.text_cache do
            Cache.measure(ctx.text_cache, query)
          else
            [res] = ctx.measurer.measure_batch([query])
            res
          end
      end

    height =
      case Map.get(visual, :max_lines) do
        max_lines
        when is_integer(max_lines) and max_lines > 0 and result.line_count > max_lines ->
          max_lines * (result.height / result.line_count)

        _ ->
          result.height
      end

    {result.width * 1.0, height * 1.0}
  end

  ## Flex & Absolute Children Layout

  defp layout_children(node, style, px, py, pw, ph, ctx, acc) do
    children_ids = Map.get(node, :children_ids, [])

    if children_ids == [] do
      acc
    else
      {pt, pr, pb, pl} = style.padding
      content_x = px + pl
      content_y = py + pt
      content_w = max(0.0, pw - pl - pr)
      content_h = max(0.0, ph - pt - pb)
      is_row = style.direction == :row

      {items_rev, abs_rev, n, margin_sum, base_sum, total_grow, total_shrink_scaled, acc} =
        collect_and_measure_children(
          children_ids,
          content_w,
          content_h,
          is_row,
          ctx,
          [],
          [],
          0,
          0.0,
          0.0,
          0.0,
          0.0,
          acc
        )

      acc =
        if n == 0 do
          acc
        else
          items = :lists.reverse(items_rev)

          layout_flow_items(
            items,
            n,
            margin_sum,
            base_sum,
            total_grow,
            total_shrink_scaled,
            style,
            is_row,
            content_x,
            content_y,
            content_w,
            content_h,
            ctx,
            acc
          )
        end

      if abs_rev == [] do
        acc
      else
        layout_abs_children(:lists.reverse(abs_rev), px, py, pw, ph, ctx, acc)
      end
    end
  end

  defp collect_and_measure_children(
         [],
         _cw,
         _ch,
         _is_row,
         _ctx,
         items_rev,
         abs_rev,
         n,
         margin_sum,
         base_sum,
         total_grow,
         total_shrink_scaled,
         acc
       ) do
    {items_rev, abs_rev, n, margin_sum, base_sum, total_grow, total_shrink_scaled, acc}
  end

  defp collect_and_measure_children(
         [child_id | rest],
         cw,
         ch,
         is_row,
         ctx,
         items_rev,
         abs_rev,
         n,
         margin_sum,
         base_sum,
         total_grow,
         total_shrink_scaled,
         acc
       ) do
    case Map.get(ctx.nodes, child_id) do
      nil ->
        collect_and_measure_children(
          rest,
          cw,
          ch,
          is_row,
          ctx,
          items_rev,
          abs_rev,
          n,
          margin_sum,
          base_sum,
          total_grow,
          total_shrink_scaled,
          acc
        )

      child_node ->
        {cstyle, acc} = get_style(child_id, child_node, acc)

        if cstyle.position == :absolute do
          collect_and_measure_children(
            rest,
            cw,
            ch,
            is_row,
            ctx,
            items_rev,
            [{child_id, cstyle} | abs_rev],
            n,
            margin_sum,
            base_sum,
            total_grow,
            total_shrink_scaled,
            acc
          )
        else
          {mt, mr, mb, ml} = cstyle.margin
          c_avail_w = max(0.0, cw - ml - mr)
          c_avail_h = max(0.0, ch - mt - mb)
          {mw, mh, acc} = measure_node(child_id, cw, ch, c_avail_w, c_avail_h, ctx, acc)

          {base_main, base_cross, min_main, max_main, min_cross, max_cross, m_main_start,
           m_main_end, m_cross_start, m_cross_end,
           cross_spec} =
            if is_row do
              {mw, mh, cstyle.min_width, cstyle.max_width, cstyle.min_height, cstyle.max_height,
               ml, mr, mt, mb, cstyle.height}
            else
              {mh, mw, cstyle.min_height, cstyle.max_height, cstyle.min_width, cstyle.max_width,
               mt, mb, ml, mr, cstyle.width}
            end

          grow = cstyle.flex_grow
          shrink = cstyle.flex_shrink

          item =
            flex_item(
              id: child_id,
              base_main: base_main,
              base_cross: base_cross,
              min_main: min_main,
              max_main: max_main,
              min_cross: min_cross,
              max_cross: max_cross,
              m_main_start: m_main_start,
              m_main_end: m_main_end,
              m_cross_start: m_cross_start,
              m_cross_end: m_cross_end,
              cross_spec: cross_spec,
              grow: grow,
              shrink: shrink
            )

          new_grow = if grow > 0.0, do: total_grow + grow, else: total_grow

          new_shrink =
            if shrink > 0.0 and base_main > 0.0,
              do: total_shrink_scaled + shrink * base_main,
              else: total_shrink_scaled

          collect_and_measure_children(
            rest,
            cw,
            ch,
            is_row,
            ctx,
            [item | items_rev],
            abs_rev,
            n + 1,
            margin_sum + m_main_start + m_main_end,
            base_sum + base_main,
            new_grow,
            new_shrink,
            acc
          )
        end
    end
  end

  defp layout_flow_items(
         items,
         n,
         margin_sum,
         base_sum,
         total_grow,
         total_shrink_scaled,
         parent_style,
         is_row,
         cx,
         cy,
         cw,
         ch,
         ctx,
         acc
       ) do
    content_main = if is_row, do: cw, else: ch
    content_cross = if is_row, do: ch, else: cw
    content_main_start = if is_row, do: cx, else: cy
    content_cross_start = if is_row, do: cy, else: cx
    gap = parent_style.gap
    align = parent_style.align
    total_gap = if n > 1, do: gap * (n - 1), else: 0.0
    used_fixed = margin_sum + total_gap
    free_space = content_main - used_fixed - base_sum

    cond do
      free_space > 1.0e-6 and total_grow > 0.0 ->
        entries =
          items
          |> to_grow_entries()
          |> grow_loop(content_main - used_fixed)

        total_final_main = sum_entry_sizes(entries, 0.0)
        remaining = content_main - (margin_sum + total_final_main + total_gap)
        {start_offset, extra_gap} = justify_offsets(parent_style.justify, remaining, n)

        position_flow_entries(
          entries,
          content_main_start + start_offset,
          content_cross,
          content_cross_start,
          gap,
          extra_gap,
          align,
          is_row,
          ctx,
          acc
        )

      free_space < -1.0e-6 and total_shrink_scaled > 0.0 ->
        entries =
          items
          |> to_shrink_entries()
          |> shrink_loop(content_main - used_fixed)

        total_final_main = sum_entry_sizes(entries, 0.0)
        remaining = content_main - (margin_sum + total_final_main + total_gap)
        {start_offset, extra_gap} = justify_offsets(parent_style.justify, remaining, n)

        position_flow_entries(
          entries,
          content_main_start + start_offset,
          content_cross,
          content_cross_start,
          gap,
          extra_gap,
          align,
          is_row,
          ctx,
          acc
        )

      true ->
        remaining = content_main - (margin_sum + base_sum + total_gap)
        {start_offset, extra_gap} = justify_offsets(parent_style.justify, remaining, n)

        position_flow_items_direct(
          items,
          content_main_start + start_offset,
          content_cross,
          content_cross_start,
          gap,
          extra_gap,
          align,
          is_row,
          ctx,
          acc
        )
    end
  end

  defp position_flow_items_direct(
         [],
         _cursor,
         _content_cross,
         _content_cross_start,
         _gap,
         _extra_gap,
         _align,
         _is_row,
         _ctx,
         acc
       ) do
    acc
  end

  defp position_flow_items_direct(
         [flex_item(base_main: final_main) = item | rest],
         cursor,
         content_cross,
         content_cross_start,
         gap,
         extra_gap,
         align,
         is_row,
         ctx,
         acc
       ) do
    {next_cursor, acc} =
      place_flow_item(
        item,
        final_main,
        cursor,
        content_cross,
        content_cross_start,
        gap,
        extra_gap,
        align,
        is_row,
        ctx,
        acc
      )

    position_flow_items_direct(
      rest,
      next_cursor,
      content_cross,
      content_cross_start,
      gap,
      extra_gap,
      align,
      is_row,
      ctx,
      acc
    )
  end

  defp position_flow_entries(
         [],
         _cursor,
         _content_cross,
         _content_cross_start,
         _gap,
         _extra_gap,
         _align,
         _is_row,
         _ctx,
         acc
       ) do
    acc
  end

  defp position_flow_entries(
         [{item, final_main, _frozen} | rest],
         cursor,
         content_cross,
         content_cross_start,
         gap,
         extra_gap,
         align,
         is_row,
         ctx,
         acc
       ) do
    {next_cursor, acc} =
      place_flow_item(
        item,
        final_main,
        cursor,
        content_cross,
        content_cross_start,
        gap,
        extra_gap,
        align,
        is_row,
        ctx,
        acc
      )

    position_flow_entries(
      rest,
      next_cursor,
      content_cross,
      content_cross_start,
      gap,
      extra_gap,
      align,
      is_row,
      ctx,
      acc
    )
  end

  defp place_flow_item(
         flex_item(
           id: cid,
           m_main_start: m_main_start,
           m_main_end: m_main_end,
           m_cross_start: m_cross_start,
           m_cross_end: m_cross_end
         ) = item,
         final_main,
         cursor,
         content_cross,
         content_cross_start,
         gap,
         extra_gap,
         align,
         is_row,
         ctx,
         acc
       ) do
    {final_cross, acc} =
      resolve_cross_size(item, final_main, content_cross, align, is_row, ctx, acc)

    main_pos = cursor + m_main_start
    outer_cross = m_cross_start + final_cross + m_cross_end
    cross_space = content_cross - outer_cross

    cross_pos =
      case align do
        :center -> content_cross_start + cross_space / 2.0 + m_cross_start
        :end -> content_cross_start + cross_space + m_cross_start
        _ -> content_cross_start + m_cross_start
      end

    {child_x, child_y, child_w, child_h} =
      if is_row do
        {main_pos, cross_pos, final_main, final_cross}
      else
        {cross_pos, main_pos, final_cross, final_main}
      end

    acc = layout_node(cid, child_x, child_y, child_w, child_h, false, ctx, acc)
    next_cursor = cursor + m_main_start + final_main + m_main_end + gap + extra_gap
    {next_cursor, acc}
  end

  defp to_grow_entries([]), do: []

  defp to_grow_entries([flex_item(base_main: base, grow: grow) = item | rest]) do
    [{item, base, grow <= 0.0} | to_grow_entries(rest)]
  end

  defp to_shrink_entries([]), do: []

  defp to_shrink_entries([flex_item(base_main: base, shrink: shrink) = item | rest]) do
    [{item, base, shrink <= 0.0 or base <= 0.0} | to_shrink_entries(rest)]
  end

  defp sum_entry_sizes([], sum), do: sum

  defp sum_entry_sizes([{_item, size, _frozen} | rest], sum) do
    sum_entry_sizes(rest, sum + size)
  end

  # CSS Flexbox grow/shrink clamping: any item hitting min/max is frozen at its
  # bound and the remaining free space or deficit is redistributed iteratively.
  defp grow_loop(entries, target_total) do
    {total_grow, frozen_sum, unfrozen_base_sum} = grow_sums(entries, 0.0, 0.0, 0.0)
    remaining_free = target_total - frozen_sum - unfrozen_base_sum

    if total_grow <= 0.0 or remaining_free <= 1.0e-6 do
      entries
    else
      {updated, any_clamped?} = grow_step(entries, remaining_free, total_grow, false)

      if any_clamped? do
        grow_loop(updated, target_total)
      else
        updated
      end
    end
  end

  defp grow_sums([], g_acc, f_acc, u_acc), do: {g_acc, f_acc, u_acc}

  defp grow_sums([{_item, size, true} | rest], g_acc, f_acc, u_acc) do
    grow_sums(rest, g_acc, f_acc + size, u_acc)
  end

  defp grow_sums(
         [{flex_item(base_main: base, grow: grow), _size, false} | rest],
         g_acc,
         f_acc,
         u_acc
       ) do
    grow_sums(rest, g_acc + grow, f_acc, u_acc + base)
  end

  defp grow_step([], _rem, _total_grow, clamped?), do: {[], clamped?}

  defp grow_step([{_item, _size, true} = entry | rest], rem, total_grow, clamped?) do
    {tail, final_clamped?} = grow_step(rest, rem, total_grow, clamped?)
    {[entry | tail], final_clamped?}
  end

  defp grow_step(
         [
           {flex_item(base_main: base, grow: grow, min_main: min_m, max_main: max_m) = item,
            _size, false}
           | rest
         ],
         rem,
         total_grow,
         clamped?
       ) do
    raw = base + rem * (grow / total_grow)
    clamped = clamp_dim(raw, min_m, max_m)

    {entry, next_clamped?} =
      if clamped != raw do
        {{item, clamped, true}, true}
      else
        {{item, raw, false}, clamped?}
      end

    {tail, final_clamped?} = grow_step(rest, rem, total_grow, next_clamped?)
    {[entry | tail], final_clamped?}
  end

  defp shrink_loop(entries, target_total) do
    {total_scaled, frozen_sum, unfrozen_base_sum} = shrink_sums(entries, 0.0, 0.0, 0.0)
    deficit = frozen_sum + unfrozen_base_sum - target_total

    if total_scaled <= 0.0 or deficit <= 1.0e-6 do
      entries
    else
      {updated, any_clamped?} = shrink_step(entries, deficit, total_scaled, false)

      if any_clamped? do
        shrink_loop(updated, target_total)
      else
        updated
      end
    end
  end

  defp shrink_sums([], s_acc, f_acc, u_acc), do: {s_acc, f_acc, u_acc}

  defp shrink_sums([{_item, size, true} | rest], s_acc, f_acc, u_acc) do
    shrink_sums(rest, s_acc, f_acc + size, u_acc)
  end

  defp shrink_sums(
         [{flex_item(base_main: base, shrink: shrink), _size, false} | rest],
         s_acc,
         f_acc,
         u_acc
       ) do
    shrink_sums(rest, s_acc + shrink * base, f_acc, u_acc + base)
  end

  defp shrink_step([], _deficit, _total_scaled, clamped?), do: {[], clamped?}

  defp shrink_step([{_item, _size, true} = entry | rest], deficit, total_scaled, clamped?) do
    {tail, final_clamped?} = shrink_step(rest, deficit, total_scaled, clamped?)
    {[entry | tail], final_clamped?}
  end

  defp shrink_step(
         [
           {flex_item(base_main: base, shrink: shrink, min_main: min_m, max_main: max_m) = item,
            _size, false}
           | rest
         ],
         deficit,
         total_scaled,
         clamped?
       ) do
    factor = shrink * base / total_scaled
    raw = base - deficit * factor
    clamped = clamp_dim(raw, min_m, max_m)

    {entry, next_clamped?} =
      if clamped != raw do
        {{item, clamped, true}, true}
      else
        {{item, raw, false}, clamped?}
      end

    {tail, final_clamped?} = shrink_step(rest, deficit, total_scaled, next_clamped?)
    {[entry | tail], final_clamped?}
  end

  defp resolve_cross_size(
         flex_item(
           id: cid,
           base_main: base_main,
           base_cross: base_cross,
           min_cross: min_cross,
           max_cross: max_cross,
           m_cross_start: m_cross_start,
           m_cross_end: m_cross_end,
           cross_spec: cross_spec
         ),
         final_main,
         content_cross,
         align,
         is_row,
         ctx,
         acc
       ) do
    avail_cross = max(0.0, content_cross - m_cross_start - m_cross_end)

    cond do
      cross_spec == :auto and align == :stretch ->
        {clamp_dim(avail_cross, min_cross, max_cross), acc}

      cross_spec == :auto and is_row and abs(final_main - base_main) > 1.0e-6 ->
        {_mw, mh, acc} =
          measure_node(cid, final_main, content_cross, final_main, avail_cross, ctx, acc)

        {clamp_dim(mh, min_cross, max_cross), acc}

      true ->
        {base_cross, acc}
    end
  end

  defp justify_offsets(:start, _remaining, _n), do: {0.0, 0.0}
  defp justify_offsets(:end, remaining, _n), do: {remaining, 0.0}
  defp justify_offsets(:center, remaining, _n), do: {remaining / 2.0, 0.0}

  defp justify_offsets(:space_between, remaining, n) do
    if n > 1 and remaining > 0.0 do
      {0.0, remaining / (n - 1)}
    else
      {0.0, 0.0}
    end
  end

  defp justify_offsets(:space_around, remaining, n) do
    if n > 0 and remaining > 0.0 do
      step = remaining / n
      {step / 2.0, step}
    else
      {0.0, 0.0}
    end
  end

  defp justify_offsets(:space_evenly, remaining, n) do
    if n > 0 and remaining > 0.0 do
      step = remaining / (n + 1)
      {step, step}
    else
      {0.0, 0.0}
    end
  end

  defp layout_abs_children([], _px, _py, _pw, _ph, _ctx, acc), do: acc

  defp layout_abs_children([{cid, cstyle} | rest], px, py, pw, ph, ctx, acc) do
    {mt, mr, mb, ml} = cstyle.margin
    avail_w = max(0.0, pw - ml - mr)
    avail_h = max(0.0, ph - mt - mb)

    w_spec = resolve_explicit_dim(cstyle.width, pw)
    h_spec = resolve_explicit_dim(cstyle.height, ph)

    w_from_offsets =
      if w_spec == :auto and cstyle.left != nil and cstyle.right != nil do
        max(0.0, pw - cstyle.left - cstyle.right - ml - mr)
      else
        w_spec
      end

    h_from_offsets =
      if h_spec == :auto and cstyle.top != nil and cstyle.bottom != nil do
        max(0.0, ph - cstyle.top - cstyle.bottom - mt - mb)
      else
        h_spec
      end

    {cw, ch, next_acc} =
      if w_from_offsets == :auto or h_from_offsets == :auto do
        measure_w = if is_number(w_from_offsets), do: w_from_offsets, else: avail_w
        measure_h = if is_number(h_from_offsets), do: h_from_offsets, else: avail_h
        {mw, mh, m_acc} = measure_node(cid, pw, ph, measure_w, measure_h, ctx, acc)

        final_w =
          if is_number(w_from_offsets),
            do: clamp_dim(w_from_offsets, cstyle.min_width, cstyle.max_width),
            else: mw

        final_h =
          if is_number(h_from_offsets),
            do: clamp_dim(h_from_offsets, cstyle.min_height, cstyle.max_height),
            else: mh

        {final_w, final_h, m_acc}
      else
        {
          clamp_dim(w_from_offsets, cstyle.min_width, cstyle.max_width),
          clamp_dim(h_from_offsets, cstyle.min_height, cstyle.max_height),
          acc
        }
      end

    ax =
      cond do
        cstyle.left != nil -> px + cstyle.left + ml
        cstyle.right != nil -> px + pw - cstyle.right - mr - cw
        true -> px + ml
      end

    ay =
      cond do
        cstyle.top != nil -> py + cstyle.top + mt
        cstyle.bottom != nil -> py + ph - cstyle.bottom - mb - ch
        true -> py + mt
      end

    acc = layout_node(cid, ax, ay, cw, ch, false, ctx, next_acc)
    layout_abs_children(rest, px, py, pw, ph, ctx, acc)
  end

  ## Dimension math helpers

  defp resolve_explicit_dim(:auto, _ref), do: :auto
  defp resolve_explicit_dim({:percent, _pct}, :infinity), do: :auto
  defp resolve_explicit_dim({:percent, pct}, ref) when is_number(ref), do: ref * pct / 100.0
  defp resolve_explicit_dim(v, _ref) when is_number(v), do: v * 1.0

  defp clamp_dim(val, min_val, :infinity), do: max(0.0, max(val, min_val))
  defp clamp_dim(val, min_val, max_val), do: max(0.0, min(max(val, min_val), max_val))

  defp min_max_dim(:infinity, max_val), do: max_val
  defp min_max_dim(avail, :infinity), do: max(0.0, avail)
  defp min_max_dim(avail, max_val), do: max(0.0, min(avail, max_val))

  defp subtract_dim(:infinity, _sub), do: :infinity
  defp subtract_dim(val, sub), do: max(0.0, val - sub)

  defp subtract_padding(:infinity, _pad, :infinity), do: :infinity
  defp subtract_padding(:infinity, pad, max_val), do: max(0.0, max_val - pad)
  defp subtract_padding(avail, pad, :infinity), do: max(0.0, avail - pad)
  defp subtract_padding(avail, pad, max_val), do: max(0.0, min(avail, max_val) - pad)
end
