defmodule Vitro.DevTools.Inspector do
  @moduledoc """
  Runtime and tree inspection utilities for debugging live Vitro applications.

  Produces structured tree snapshots combining `Vitro.Reconciler.State` nodes
  with computed `Vitro.Layout.Box` frames, formats ASCII tree visualizations,
  and inspects live `Vitro.Runtime` GenServer state and BEAM process metrics.
  """

  alias Vitro.Layout
  alias Vitro.Layout.Box
  alias Vitro.Reconciler

  @type inspected_node :: %{
          id: pos_integer(),
          type: atom(),
          key: term(),
          frame: Box.t() | nil,
          visual: map(),
          layout: map(),
          children: [inspected_node()]
        }

  @type runtime_summary :: %{
          render_count: non_neg_integer(),
          focused_node: pos_integer() | nil,
          memory_bytes: non_neg_integer(),
          process_info: map(),
          component_count: non_neg_integer()
        }

  @doc """
  Builds a hierarchical map of nodes combining `reconciler_state` metadata with
  computed layout frames from `layout_state`.

  Returns `nil` when `reconciler_state` has no mounted root node.
  """
  @spec inspect_tree(Reconciler.State.t() | map(), Layout.State.t() | map() | nil) ::
          inspected_node() | nil
  def inspect_tree(reconciler_state, layout_state \\ %Layout.State{})

  def inspect_tree(%{root_id: nil}, _layout_state), do: nil

  def inspect_tree(%{root_id: root_id, nodes: nodes}, layout_state) when is_map(nodes) do
    frames = extract_frames(layout_state)
    build_tree(root_id, nodes, frames)
  end

  @doc """
  Formats `reconciler_state` and `layout_state` into a human-readable ASCII
  tree showing each node's ID, primitive type, and `{x, y, w, h}` layout box.
  """
  @spec format_tree(Reconciler.State.t() | map(), Layout.State.t() | map() | nil) :: String.t()
  def format_tree(reconciler_state, layout_state \\ %Layout.State{}) do
    case inspect_tree(reconciler_state, layout_state) do
      nil ->
        "(empty tree)"

      root ->
        format_node(root, "", true, true)
        |> IO.iodata_to_binary()
    end
  end

  @doc """
  Inspects a live `Vitro.Runtime` process and returns a summary map containing
  `render_count`, `focused_node`, `memory_bytes`, `process_info`, and
  `component_count`.
  """
  @spec inspect_runtime(GenServer.server()) :: runtime_summary()
  def inspect_runtime(runtime_pid) do
    pid = resolve_pid!(runtime_pid)
    state = :sys.get_state(pid)

    info_list =
      Process.info(pid, [
        :memory,
        :message_queue_len,
        :reductions,
        :status,
        :heap_size,
        :stack_size,
        :total_heap_size
      ]) || []

    process_info = Map.new(info_list)

    %{
      render_count: Map.get(state, :render_count, 0),
      focused_node: Map.get(state, :focused_node_id),
      memory_bytes: Map.get(process_info, :memory, 0),
      process_info: process_info,
      component_count: state |> Map.get(:components, %{}) |> map_size()
    }
  end

  # --- Private Helpers ---

  defp extract_frames(nil), do: %{}
  defp extract_frames(%{frames: frames}) when is_map(frames), do: frames
  defp extract_frames(_), do: %{}

  defp build_tree(node_id, nodes, frames) do
    case Map.fetch(nodes, node_id) do
      {:ok, entry} ->
        children =
          entry
          |> Map.get(:children_ids, [])
          |> Enum.map(&build_tree(&1, nodes, frames))
          |> Enum.reject(&is_nil/1)

        %{
          id: entry.id,
          type: entry.type,
          key: Map.get(entry, :key),
          frame: Map.get(frames, node_id),
          visual: Map.get(entry, :visual, %{}),
          layout: Map.get(entry, :layout, %{}),
          children: children
        }

      :error ->
        nil
    end
  end

  defp format_node(node, prefix, is_last?, is_root?) do
    connector =
      cond do
        is_root? -> ""
        is_last? -> "└── "
        true -> "├── "
      end

    box_str = format_frame(node.frame)
    key_str = if node.key != nil, do: " key=#{inspect(node.key)}", else: ""

    line = [
      prefix,
      connector,
      "#",
      Integer.to_string(node.id),
      " :",
      Atom.to_string(node.type),
      key_str,
      " ",
      box_str
    ]

    child_prefix =
      cond do
        is_root? -> ""
        is_last? -> prefix <> "    "
        true -> prefix <> "│   "
      end

    children = node.children
    last_idx = length(children) - 1

    child_lines =
      children
      |> Enum.with_index()
      |> Enum.map(fn {child, idx} ->
        ["\n", format_node(child, child_prefix, idx == last_idx, false)]
      end)

    [line | child_lines]
  end

  defp format_frame(%Box{x: x, y: y, width: w, height: h}) do
    "{#{format_num(x)}, #{format_num(y)}, #{format_num(w)}, #{format_num(h)}}"
  end

  defp format_frame(%{x: x, y: y, width: w, height: h}) do
    "{#{format_num(x)}, #{format_num(y)}, #{format_num(w)}, #{format_num(h)}}"
  end

  defp format_frame(_nil_or_other), do: "{nil, nil, nil, nil}"

  defp format_num(n) when is_float(n) do
    n
    |> Float.round(2)
    |> Float.to_string()
  end

  defp format_num(n) when is_integer(n), do: Integer.to_string(n)
  defp format_num(other), do: inspect(other)

  defp resolve_pid!(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      pid
    else
      exit({:noproc, {__MODULE__, :inspect_runtime, [pid]}})
    end
  end

  defp resolve_pid!(server) do
    case GenServer.whereis(server) do
      pid when is_pid(pid) -> pid
      nil -> exit({:noproc, {__MODULE__, :inspect_runtime, [server]}})
    end
  end
end
