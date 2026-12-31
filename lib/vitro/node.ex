defmodule Vitro.Node do
  @moduledoc """
  Declarative virtual UI node representation for Vitro.

  A `Vitro.Node` captures a primitive (or `:component`) type, optional `:key`
  and `:memo` hints for O(1)/O(n) reconciliation, partitioned `:layout`,
  `:visual`, and `:events` property maps, and child nodes.
  """

  alias Vitro.Primitive

  @typedoc "Supported virtual node type."
  @type node_type :: Primitive.t() | :component

  @typedoc "Virtual UI node struct."
  @type t :: %__MODULE__{
          type: node_type(),
          key: term(),
          memo: term(),
          layout: map(),
          visual: map(),
          events: map(),
          children: [t()]
        }

  defstruct [:type, :key, :memo, layout: %{}, visual: %{}, events: %{}, children: []]

  @layout_props MapSet.new([
                  :width,
                  :height,
                  :min_width,
                  :min_height,
                  :max_width,
                  :max_height,
                  :padding,
                  :margin,
                  :gap,
                  :flex_grow,
                  :flex_shrink,
                  :justify,
                  :direction,
                  :position,
                  :top,
                  :left,
                  :right,
                  :bottom
                ])

  @visual_props MapSet.new([
                  :tooltip,
                  :context_menu,
                  :accept_file_drop,
                  :multiline,
                  :rows
                ])

  @event_props MapSet.new([
                 :on_context_menu,
                 :on_file_drop
               ])

  @doc """
  Constructs a `Vitro.Node` of `type`, partitioning `opts` into `:key`, `:memo`,
  `:layout`, `:visual`, and `:events`.

  Accepts either a keyword list or a map for `opts`. `:align` is placed in
  `:visual` when `type == :text`, and in `:layout` for all other primitives.
  """
  @spec new(node_type(), keyword() | map(), [t()] | t() | nil) :: t()
  def new(type, opts \\ [], children \\ []) do
    unless type == :component or Primitive.valid?(type) do
      raise ArgumentError, "unknown Vitro.Node type: #{inspect(type)}"
    end

    {key, memo, layout, visual, events} = partition_opts(type, opts)

    key =
      if type == :component and is_nil(key) and Map.has_key?(visual, :module) and
           Map.has_key?(visual, :id) do
        {:component, visual.module, visual.id}
      else
        key
      end

    %__MODULE__{
      type: type,
      key: key,
      memo: memo,
      layout: layout,
      visual: visual,
      events: events,
      children: normalize_children(children)
    }
  end

  @doc """
  Builds a `:window` node.

  Accepts `(opts, children)`, `(children)` when `children` is a list of nodes,
  or `(title, opts)` when the first argument is a binary title string.
  """
  @spec window(keyword() | map() | String.t() | [t()], [t()] | keyword() | map()) :: t()
  def window(opts_or_title_or_children \\ [], children_or_opts \\ [])

  def window(title, opts_or_children) when is_binary(title) do
    if node_list?(opts_or_children) do
      new(:window, [title: title], opts_or_children)
    else
      new(:window, put_opt(opts_or_children, :title, title), [])
    end
  end

  def window(children, []) when is_list(children) do
    if node_list?(children) do
      new(:window, [], children)
    else
      new(:window, children, [])
    end
  end

  def window(opts, children) do
    new(:window, opts, children)
  end

  @doc """
  Builds a `:view` container node.
  """
  @spec view(keyword() | map() | [t()], [t()]) :: t()
  def view(opts_or_children \\ [], children \\ [])

  def view(children, []) when is_list(children) do
    if node_list?(children) do
      new(:view, [], children)
    else
      new(:view, children, [])
    end
  end

  def view(opts, children) do
    new(:view, opts, children)
  end

  @doc """
  Builds a `:text` node with `content` stored in `:visual`.
  """
  @spec text(String.t(), keyword() | map()) :: t()
  def text(content, opts \\ []) when is_binary(content) do
    new(:text, put_opt(opts, :content, content), [])
  end

  @doc """
  Builds a `:text_input` node.

  When the first argument is a binary, it is stored as `:value` in `:visual`.
  """
  @spec text_input(keyword() | map() | String.t(), keyword() | map() | [t()]) :: t()
  def text_input(opts_or_value \\ [], opts_or_children \\ [])

  def text_input(value, opts) when is_binary(value) do
    new(:text_input, put_opt(opts, :value, value), [])
  end

  def text_input(opts, children) do
    new(:text_input, opts, children)
  end

  @doc """
  Builds an `:image` node.

  When the first argument is a binary, it is stored as `:source` in `:visual`.
  """
  @spec image(keyword() | map() | String.t(), keyword() | map() | [t()]) :: t()
  def image(opts_or_source \\ [], opts_or_children \\ [])

  def image(source, opts) when is_binary(source) do
    new(:image, put_opt(opts, :source, source), [])
  end

  def image(opts, children) do
    new(:image, opts, children)
  end

  @doc """
  Builds a `:scroll_view` container node.
  """
  @spec scroll_view(keyword() | map() | [t()], [t()]) :: t()
  def scroll_view(opts_or_children \\ [], children \\ [])

  def scroll_view(children, []) when is_list(children) do
    if node_list?(children) do
      new(:scroll_view, [], children)
    else
      new(:scroll_view, children, [])
    end
  end

  def scroll_view(opts, children) do
    new(:scroll_view, opts, children)
  end

  @doc """
  Builds a `:canvas` node.
  """
  @spec canvas(keyword() | map(), [t()]) :: t()
  def canvas(opts \\ [], children \\ []) do
    new(:canvas, opts, children)
  end

  @doc """
  Builds a stateful `:component` placeholder node for `Vitro.Runtime`.
  """
  @spec component(module(), term(), map() | keyword()) :: t()
  def component(module, id, props \\ %{}) when is_atom(module) do
    props_map = if is_list(props), do: Map.new(props), else: props

    %__MODULE__{
      type: :component,
      key: {:component, module, id},
      visual: %{module: module, id: id, props: props_map}
    }
  end

  # --- Private Helpers ---

  defp partition_opts(type, opts) when is_list(opts) or is_map(opts) do
    Enum.reduce(opts, {nil, nil, %{}, %{}, %{}}, fn {k, v}, {key, memo, layout, visual, events} ->
      case k do
        :key ->
          {v, memo, layout, visual, events}

        :memo ->
          {key, v, layout, visual, events}

        _ ->
          case categorize_prop(type, k) do
            :layout -> {key, memo, Map.put(layout, k, v), visual, events}
            :visual -> {key, memo, layout, Map.put(visual, k, normalize_visual(k, v)), events}
            :event -> {key, memo, layout, visual, Map.put(events, k, v)}
          end
      end
    end)
  end

  defp normalize_visual(:context_menu, items) when is_list(items) do
    Enum.map_join(items, "|", &to_string/1)
  end

  defp normalize_visual(_key, value), do: value

  defp categorize_prop(:text, :align), do: :visual
  defp categorize_prop(_type, :align), do: :layout

  defp categorize_prop(type, prop) do
    cond do
      MapSet.member?(@layout_props, prop) ->
        :layout

      MapSet.member?(@event_props, prop) ->
        :event

      MapSet.member?(@visual_props, prop) ->
        :visual

      true ->
        case Primitive.prop_category(prop) do
          :layout -> :layout
          :visual -> :visual
          :event -> :event
          :unknown when type == :component -> :visual
          :unknown -> :visual
        end
    end
  end

  defp normalize_children(children) do
    children
    |> List.wrap()
    |> List.flatten()
    |> Enum.reject(&is_nil/1)
  end

  defp node_list?([%__MODULE__{} | _]), do: true
  defp node_list?([nil | rest]), do: node_list?(rest)
  defp node_list?(_), do: false

  defp put_opt(opts, key, value) when is_map(opts), do: Map.put(opts, key, value)
  defp put_opt(opts, key, value) when is_list(opts), do: Keyword.put(opts, key, value)
end
