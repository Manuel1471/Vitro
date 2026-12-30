defmodule Vitro.VirtualList do
  @moduledoc """
  High-performance virtualized list windowing engine for Vitro.

  Computes visible item ranges in O(1) time and mounts only the visible rows
  plus a configurable overscan buffer inside a `:scroll_view` with exact
  `content_height`, allowing 100,000+ item lists to render with minimal node
  allocations.
  """

  alias Vitro.Node

  @default_item_height 40.0
  @default_viewport_height 400.0
  @default_overscan 3

  @typedoc "Result of `visible_range/5` describing the mounted window."
  @type range_result :: %{
          start_index: non_neg_integer(),
          end_index: integer(),
          offset_y: float(),
          total_height: float(),
          visible_count: non_neg_integer()
        }

  @typedoc "Data source supported by `render/3`."
  @type items_source ::
          list()
          | tuple()
          | {non_neg_integer(), (non_neg_integer() -> term())}
          | {non_neg_integer(), (non_neg_integer(), non_neg_integer() -> [term()])}
          | non_neg_integer()

  @doc """
  Computes the visible item range and scroll offset in O(1) time.

  ## Options

    * `:overscan` - Extra items rendered above and below the viewport (default `3`).
  """
  @spec visible_range(
          non_neg_integer(),
          number(),
          number(),
          number(),
          keyword()
        ) :: range_result()
  def visible_range(total_count, item_height, scroll_y, viewport_height, opts \\ [])
      when is_integer(total_count) and is_number(item_height) and is_number(scroll_y) and
             is_number(viewport_height) and is_list(opts) do
    ih = item_height * 1.0
    vh = max(0.0, viewport_height * 1.0)
    overscan = max(0, Keyword.get(opts, :overscan, @default_overscan))

    cond do
      total_count <= 0 or ih <= 0.0 ->
        %{
          start_index: 0,
          end_index: -1,
          offset_y: 0.0,
          total_height: 0.0,
          visible_count: 0
        }

      vh <= 0.0 ->
        %{
          start_index: 0,
          end_index: -1,
          offset_y: 0.0,
          total_height: total_count * ih,
          visible_count: 0
        }

      true ->
        total_height = total_count * ih
        max_scroll = max(0.0, total_height - vh)
        clamped_scroll = (scroll_y * 1.0) |> max(0.0) |> min(max_scroll)

        first_visible =
          clamped_scroll
          |> Kernel./(ih)
          |> Float.floor()
          |> trunc()
          |> min(total_count - 1)
          |> max(0)

        last_visible =
          ((clamped_scroll + vh) / ih - 1.0e-9)
          |> Float.ceil()
          |> trunc()
          |> Kernel.-(1)
          |> min(total_count - 1)
          |> max(first_visible)

        start_index = max(0, first_visible - overscan)
        end_index = min(total_count - 1, last_visible + overscan)
        visible_count = max(0, end_index - start_index + 1)

        %{
          start_index: start_index,
          end_index: end_index,
          offset_y: start_index * ih,
          total_height: total_height,
          visible_count: visible_count
        }
    end
  end

  @doc """
  Renders a virtualized `:scroll_view` mounting only the visible slice + overscan.

  `items_or_count` may be:
    * `{total_count, fetch_fn}` where `fetch_fn` is `(index -> item)` or
      `(start_index, count -> [item])` for O(1)/O(window) access on 100k+ datasets
    * a `tuple` of items (O(1) indexed access via `elem/2`)
    * a `list` of items
    * a `non_neg_integer()` count (passing the index as the item)

  `render_item_fn` may have arity 2 `(item, index -> Node.t())` or arity 1
  `(item -> Node.t())`.

  ## Options

    * `:item_height` - Fixed row height in points (default `40.0`).
    * `:scroll_y` - Current vertical scroll offset (default `0.0`).
    * `:viewport_height` - Visible viewport height (defaults to `:height` or `400.0`).
    * `:overscan` - Extra items rendered above and below (default `3`).
    * `:key` - Key for the outer `:scroll_view` (default `:virtual_list`).
    * Any remaining options (`:width`, `:height`, `:flex_grow`, `:on_scroll`,
      `:background_color`, `:show_scrollbars`, etc.) are passed to `:scroll_view`.
  """
  @spec render(items_source(), keyword() | map(), function()) :: Node.t()
  def render(items_or_count, opts \\ [], render_item_fn) when is_function(render_item_fn) do
    opts_kw = if is_map(opts), do: Map.to_list(opts), else: opts

    item_height = Keyword.get(opts_kw, :item_height, @default_item_height) * 1.0
    scroll_y = Keyword.get(opts_kw, :scroll_y, 0.0) * 1.0

    viewport_height =
      case Keyword.get(opts_kw, :viewport_height) || Keyword.get(opts_kw, :height) do
        h when is_number(h) -> h * 1.0
        _ -> @default_viewport_height
      end

    overscan = Keyword.get(opts_kw, :overscan, @default_overscan)
    list_key = Keyword.get(opts_kw, :key, :virtual_list)

    total_count = source_count(items_or_count)

    range =
      visible_range(total_count, item_height, scroll_y, viewport_height, overscan: overscan)

    rendered_children =
      if range.visible_count > 0 do
        items_or_count
        |> fetch_window(range.start_index, range.visible_count)
        |> Enum.with_index(range.start_index)
        |> Enum.map(fn {item, idx} ->
          node = invoke_renderer(render_item_fn, item, idx)
          ensure_node_key(node, idx)
        end)
      else
        []
      end

    offset_container =
      Node.view(
        [
          key: {list_key, :window},
          position: :absolute,
          top: range.offset_y,
          left: 0.0,
          right: 0.0,
          direction: :column
        ],
        rendered_children
      )

    scroll_opts =
      opts_kw
      |> Keyword.drop([:item_height, :viewport_height, :overscan])
      |> Keyword.put_new(:key, list_key)
      |> Keyword.put_new(:show_scrollbars, true)
      |> Keyword.put(:content_height, range.total_height)
      |> Keyword.put(:scroll_y, clamp_scroll(scroll_y, range.total_height, viewport_height))

    Node.scroll_view(scroll_opts, [offset_container])
  end

  # --- Private Helpers ---

  defp source_count({count, fetch_fn})
       when is_integer(count) and count >= 0 and is_function(fetch_fn),
       do: count

  defp source_count(items) when is_list(items), do: length(items)
  defp source_count(items) when is_tuple(items), do: tuple_size(items)
  defp source_count(count) when is_integer(count) and count >= 0, do: count

  defp fetch_window({_count, fetch_fn}, start_index, count) when is_function(fetch_fn, 1) do
    end_index = start_index + count - 1
    for idx <- start_index..end_index, do: fetch_fn.(idx)
  end

  defp fetch_window({_count, fetch_fn}, start_index, count) when is_function(fetch_fn, 2) do
    fetch_fn.(start_index, count)
  end

  defp fetch_window(items, start_index, count) when is_list(items) do
    items
    |> Enum.drop(start_index)
    |> Enum.take(count)
  end

  defp fetch_window(items, start_index, count) when is_tuple(items) do
    end_index = start_index + count - 1
    for idx <- start_index..end_index, do: elem(items, idx)
  end

  defp fetch_window(count, start_index, window_count) when is_integer(count) do
    end_index = start_index + window_count - 1
    Enum.to_list(start_index..end_index)
  end

  defp invoke_renderer(render_fn, item, idx) when is_function(render_fn, 2) do
    render_fn.(item, idx)
  end

  defp invoke_renderer(render_fn, item, _idx) when is_function(render_fn, 1) do
    render_fn.(item)
  end

  defp ensure_node_key(%Node{key: nil} = node, idx), do: %{node | key: {:virtual_item, idx}}
  defp ensure_node_key(%Node{} = node, _idx), do: node

  defp clamp_scroll(scroll_y, total_height, viewport_height) do
    max_scroll = max(0.0, total_height - max(0.0, viewport_height))
    scroll_y |> max(0.0) |> min(max_scroll)
  end
end
