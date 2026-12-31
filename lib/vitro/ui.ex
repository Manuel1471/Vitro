defmodule Vitro.UI do
  @moduledoc """
  Ergonomic, pure-Elixir function-based UI DSL for constructing `Vitro.Node` trees.

  Designed for clean importing (`import Vitro.UI`) with zero obscure macros.
  """

  alias Vitro.Node

  @type opts :: keyword() | map()
  @type children :: [Node.t()] | Node.t()

  @doc """
  Builds a `:window` root node.

  Accepts `(opts, children)`, `(children)`, or `(title, opts_or_children)`.
  """
  @spec window(opts() | String.t() | children(), children() | opts()) :: Node.t()
  def window(opts_or_title_or_children \\ [], children_or_opts \\ [])

  def window(%Node{} = child, []), do: Node.window([], [child])

  def window(title, opts_or_children) when is_binary(title) do
    if node_or_node_list?(opts_or_children) do
      Node.new(:window, [title: title], List.wrap(opts_or_children))
    else
      Node.window(title, opts_or_children)
    end
  end

  def window(opts_or_children, children) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:window, opts, kids)
  end

  @doc """
  Builds a vertical flex `:view` container (`direction: :column`).
  """
  @spec column(opts() | children(), children()) :: Node.t()
  def column(opts_or_children \\ [], children \\ []) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:view, put_opt(opts, :direction, :column), kids)
  end

  @doc """
  Builds a horizontal flex `:view` container (`direction: :row`).
  """
  @spec row(opts() | children(), children()) :: Node.t()
  def row(opts_or_children \\ [], children \\ []) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:view, put_opt(opts, :direction, :row), kids)
  end

  @doc """
  Builds a `:view` container suited for overlapping `:absolute` children.
  """
  @spec stack(opts() | children(), children()) :: Node.t()
  def stack(opts_or_children \\ [], children \\ []) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:view, opts, kids)
  end

  @doc """
  Builds a general `:view` container node.
  """
  @spec box(opts() | children(), children()) :: Node.t()
  def box(opts_or_children \\ [], children \\ []) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:view, opts, kids)
  end

  @doc """
  Builds a `:text` node with `content`.
  """
  @spec text(String.t() | term(), opts()) :: Node.t()
  def text(content, opts \\ [])

  def text(content, opts) when is_binary(content) do
    Node.text(content, opts)
  end

  def text(content, opts) do
    Node.text(to_string(content), opts)
  end

  @doc """
  Builds a `:text_input` node.
  """
  @spec text_input(opts()) :: Node.t()
  def text_input(opts \\ []) do
    Node.text_input(opts)
  end

  @doc """
  Builds a multi-line `:text_input` node with `multiline: true`.
  """
  @spec text_area(opts()) :: Node.t()
  def text_area(opts \\ []) when is_list(opts) or is_map(opts) do
    Node.text_input(put_opt(opts, :multiline, true))
  end

  @doc """
  Builds an `:image` node with `source` (or options containing `:source`).
  """
  @spec image(String.t() | opts(), opts()) :: Node.t()
  def image(source, opts \\ [])

  def image(source, opts) when is_binary(source) do
    Node.image(source, opts)
  end

  def image(opts, []) when is_list(opts) or is_map(opts) do
    Node.image(opts)
  end

  @doc """
  Builds a `:scroll_view` container node.
  """
  @spec scroll_view(opts() | children(), children()) :: Node.t()
  def scroll_view(opts_or_children \\ [], children \\ []) do
    {opts, kids} = split_container_args(opts_or_children, children)
    Node.new(:scroll_view, opts, kids)
  end

  @doc """
  Builds a `:canvas` drawing node.
  """
  @spec canvas(opts()) :: Node.t()
  def canvas(opts \\ []) do
    Node.canvas(opts)
  end

  @doc """
  Builds a stateful `:component` placeholder node for `Vitro.Runtime`.
  """
  @spec component(module(), term(), map() | keyword()) :: Node.t()
  def component(module, id, props \\ %{}) do
    Node.component(module, id, props)
  end

  @doc """
  Builds a flexible spacer `:view` with `flex_grow: 1.0`.
  """
  @spec spacer(opts()) :: Node.t()
  def spacer(opts \\ []) do
    Node.new(:view, put_new_opt(opts, :flex_grow, 1.0), [])
  end

  # --- Private Helpers ---

  defp split_container_args(%Node{} = child, []), do: {[], [child]}

  defp split_container_args(children, []) when is_list(children) do
    # Distinguish child node lists from empty/keyword option lists so callers
    # can omit opts (e.g. `column([text("Hi")])`).
    if node_list?(children) do
      {[], children}
    else
      {children, []}
    end
  end

  defp split_container_args(opts, children), do: {opts, children}

  defp node_or_node_list?(%Node{}), do: true
  defp node_or_node_list?(list) when is_list(list), do: node_list?(list)
  defp node_or_node_list?(_), do: false

  # Skip leading nils produced by conditional UI expressions (`if cond?, do: node`).
  defp node_list?([%Node{} | _]), do: true
  defp node_list?([nil | rest]), do: node_list?(rest)
  defp node_list?(_), do: false

  defp put_opt(opts, key, value) when is_map(opts), do: Map.put(opts, key, value)
  defp put_opt(opts, key, value) when is_list(opts), do: Keyword.put(opts, key, value)

  defp put_new_opt(opts, key, value) when is_map(opts), do: Map.put_new(opts, key, value)
  defp put_new_opt(opts, key, value) when is_list(opts), do: Keyword.put_new(opts, key, value)
end
