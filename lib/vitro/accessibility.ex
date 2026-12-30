defmodule Vitro.Accessibility do
  @moduledoc """
  Semantic accessibility tree extraction, WCAG 2.1 contrast math, and automated
  accessibility auditing for Vitro UI trees.
  """

  alias Vitro.Node
  alias Vitro.Reconciler

  @type role ::
          :window
          | :heading
          | :text
          | :textbox
          | :button
          | :image
          | :scroll_area
          | :region

  @type a11y_node :: %{
          role: role(),
          label: String.t() | nil,
          focusable: boolean(),
          disabled: boolean(),
          children: [a11y_node()]
        }

  @type rgba :: {:rgba, number(), number(), number(), number()}

  @type warning :: %{
          required(:type) => :missing_label | :low_contrast,
          required(:node_type) => atom(),
          required(:message) => String.t(),
          optional(:node_id) => pos_integer() | nil,
          optional(:ratio) => float(),
          optional(:required) => float(),
          optional(:fg) => rgba(),
          optional(:bg) => rgba()
        }

  @doc """
  Extracts a semantic accessibility tree (`%{role, label, focusable, disabled, children}`)
  from a `Vitro.Node`, a `Vitro.Reconciler.State`, or a reconciler `nodes` map.
  """
  @spec extract_tree(Node.t() | Reconciler.State.t() | map() | nil) :: a11y_node() | nil
  def extract_tree(nil), do: nil

  def extract_tree(%Node{} = node) do
    children = Enum.map(node.children, &extract_tree/1)
    extract_node_entry(node.type, node.visual, node.events, children, &node_text_content/1, node)
  end

  def extract_tree(%{root_id: nil}), do: nil

  def extract_tree(%{root_id: root_id, nodes: nodes}) when is_map(nodes) do
    extract_reconciler_node(root_id, nodes)
  end

  def extract_tree(nodes) when is_map(nodes) do
    case find_root_id(nodes) do
      nil -> nil
      root_id -> extract_reconciler_node(root_id, nodes)
    end
  end

  @doc """
  Audits a `Vitro.Node`, `Vitro.Reconciler.State`, or reconciler `nodes` map for
  accessibility issues including `:missing_label` and `:low_contrast`.
  """
  @spec audit(Node.t() | Reconciler.State.t() | map() | nil) :: [warning()]
  def audit(nil), do: []

  def audit(%Node{} = root) do
    audit_virtual_node(root, nil, [])
    |> Enum.reverse()
  end

  def audit(%{root_id: nil}), do: []

  def audit(%{root_id: root_id, nodes: nodes}) when is_map(nodes) do
    audit_reconciler_node(root_id, nodes, nil, [])
    |> Enum.reverse()
  end

  def audit(nodes) when is_map(nodes) do
    case find_root_id(nodes) do
      nil -> []
      root_id -> audit_reconciler_node(root_id, nodes, nil, []) |> Enum.reverse()
    end
  end

  @doc """
  Computes the exact WCAG 2.1 contrast ratio (`1.0..21.0`) between two RGBA
  colors using sRGB linearization and relative luminance.
  """
  @spec contrast_ratio(rgba(), rgba()) :: float()
  def contrast_ratio({:rgba, r1, g1, b1, _}, {:rgba, r2, g2, b2, _}) do
    l1 = relative_luminance(r1, g1, b1)
    l2 = relative_luminance(r2, g2, b2)
    lighter = max(l1, l2)
    darker = min(l1, l2)
    (lighter + 0.05) / (darker + 0.05)
  end

  @doc """
  Returns `true` if `fg` and `bg` meet WCAG 2.1 AA contrast requirements
  (`>= 4.5` for normal text, `>= 3.0` when `large_text: true`).
  """
  @spec wcag_aa?(rgba(), rgba(), keyword()) :: boolean()
  def wcag_aa?(fg, bg, opts \\ []) when is_list(opts) do
    threshold = if Keyword.get(opts, :large_text, false), do: 3.0, else: 4.5
    contrast_ratio(fg, bg) >= threshold
  end

  # --- Extraction Helpers ---

  defp extract_reconciler_node(node_id, nodes) do
    case Map.fetch(nodes, node_id) do
      {:ok, entry} ->
        children =
          entry
          |> Map.get(:children_ids, [])
          |> Enum.map(&extract_reconciler_node(&1, nodes))
          |> Enum.reject(&is_nil/1)

        extract_node_entry(
          entry.type,
          Map.get(entry, :visual, %{}),
          Map.get(entry, :events, %{}),
          children,
          &reconciler_text_content(&1, nodes),
          entry
        )

      :error ->
        nil
    end
  end

  defp extract_node_entry(type, visual, events, children, text_fn, source) do
    role = infer_role(type, visual, events)
    disabled = Map.get(visual, :disabled, false) == true

    label =
      explicit_label(visual) ||
        intrinsic_label(type, visual, source, text_fn)

    focusable =
      case Map.fetch(visual, :focusable) do
        {:ok, val} when is_boolean(val) -> val and not disabled
        _ -> not disabled and interactive_node?(type, events)
      end

    %{
      role: role,
      label: label,
      focusable: focusable,
      disabled: disabled,
      children: children
    }
  end

  defp infer_role(type, visual, events) do
    case Map.get(visual, :a11y_role) || Map.get(visual, :role) do
      role when is_atom(role) and role != nil ->
        role

      _ ->
        default_role(type, visual, events)
    end
  end

  defp default_role(:window, _visual, _events), do: :window
  defp default_role(:text_input, _visual, _events), do: :textbox
  defp default_role(:image, _visual, _events), do: :image
  defp default_role(:scroll_view, _visual, _events), do: :scroll_area

  defp default_role(:text, visual, _events) do
    font_size = Map.get(visual, :font_size)
    font_weight = Map.get(visual, :font_weight)

    cond do
      Map.get(visual, :heading, false) == true -> :heading
      is_number(font_size) and font_size >= 18 -> :heading
      is_number(font_size) and font_size >= 16 and bold_weight?(font_weight) -> :heading
      true -> :text
    end
  end

  defp default_role(:view, _visual, events) do
    if clickable?(events), do: :button, else: :region
  end

  defp default_role(:canvas, _visual, events) do
    if clickable?(events), do: :button, else: :region
  end

  defp default_role(_other, _visual, _events), do: :region

  defp explicit_label(visual) do
    [:accessibility_label, :a11y_label, :aria_label, :label]
    |> Enum.find_value(fn key ->
      normalize_non_empty(Map.get(visual, key))
    end)
  end

  defp intrinsic_label(:window, visual, _source, _text_fn) do
    normalize_non_empty(Map.get(visual, :title))
  end

  defp intrinsic_label(:text, visual, _source, _text_fn) do
    normalize_non_empty(Map.get(visual, :content))
  end

  defp intrinsic_label(:text_input, visual, _source, _text_fn) do
    normalize_non_empty(Map.get(visual, :placeholder))
  end

  defp intrinsic_label(:image, visual, _source, _text_fn) do
    normalize_non_empty(Map.get(visual, :alt))
  end

  defp intrinsic_label(:view, _visual, source, text_fn) do
    normalize_non_empty(text_fn.(source))
  end

  defp intrinsic_label(_type, _visual, _source, _text_fn), do: nil

  defp node_text_content(%Node{type: :text, visual: visual}) do
    normalize_non_empty(Map.get(visual, :content)) || ""
  end

  defp node_text_content(%Node{children: children}) do
    children
    |> Enum.map(&node_text_content/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp reconciler_text_content(%{type: :text, visual: visual}, _nodes) do
    normalize_non_empty(Map.get(visual, :content)) || ""
  end

  defp reconciler_text_content(%{children_ids: children_ids}, nodes) do
    children_ids
    |> Enum.map(fn cid ->
      case Map.fetch(nodes, cid) do
        {:ok, child} -> reconciler_text_content(child, nodes)
        :error -> ""
      end
    end)
    |> Enum.reject(&(&1 == ""))
    |> Enum.join(" ")
  end

  defp reconciler_text_content(_entry, _nodes), do: ""

  defp interactive_node?(:text_input, _events), do: true

  defp interactive_node?(_type, events) do
    clickable?(events) or Map.get(events, :on_focus) != nil or
      Map.get(events, :on_key_down) != nil
  end

  defp clickable?(events), do: Map.get(events, :on_click) != nil

  defp bold_weight?(weight) when weight in [:bold, :semibold, :heavy, :black], do: true
  defp bold_weight?(weight) when is_integer(weight) and weight >= 600, do: true
  defp bold_weight?(_), do: false

  defp normalize_non_empty(str) when is_binary(str) do
    if String.trim(str) == "", do: nil, else: str
  end

  defp normalize_non_empty(_), do: nil

  # --- Audit Helpers ---

  defp audit_virtual_node(%Node{} = node, inherited_bg, acc) do
    effective_bg = effective_background(node.visual, inherited_bg)

    acc =
      check_missing_label(
        node.type,
        nil,
        node.visual,
        node.events,
        &node_text_content/1,
        node,
        acc
      )

    acc = check_contrast(node.type, nil, node.visual, effective_bg, acc)

    Enum.reduce(node.children, acc, fn child, cur_acc ->
      audit_virtual_node(child, effective_bg, cur_acc)
    end)
  end

  defp audit_reconciler_node(node_id, nodes, inherited_bg, acc) do
    case Map.fetch(nodes, node_id) do
      {:ok, entry} ->
        visual = Map.get(entry, :visual, %{})
        events = Map.get(entry, :events, %{})
        effective_bg = effective_background(visual, inherited_bg)

        acc =
          check_missing_label(
            entry.type,
            entry.id,
            visual,
            events,
            &reconciler_text_content(&1, nodes),
            entry,
            acc
          )

        acc = check_contrast(entry.type, entry.id, visual, effective_bg, acc)

        entry
        |> Map.get(:children_ids, [])
        |> Enum.reduce(acc, fn child_id, cur_acc ->
          audit_reconciler_node(child_id, nodes, effective_bg, cur_acc)
        end)

      :error ->
        acc
    end
  end

  defp check_missing_label(:text_input, node_id, visual, _events, _text_fn, _source, acc) do
    has_label? =
      explicit_label(visual) != nil or
        normalize_non_empty(Map.get(visual, :placeholder)) != nil

    if has_label? do
      acc
    else
      warning = %{
        type: :missing_label,
        node_type: :text_input,
        node_id: node_id,
        message: "Interactive :text_input is missing an accessible label or placeholder"
      }

      [warning | acc]
    end
  end

  defp check_missing_label(:view, node_id, visual, events, text_fn, source, acc) do
    if clickable?(events) do
      has_label? =
        explicit_label(visual) != nil or
          normalize_non_empty(text_fn.(source)) != nil

      if has_label? do
        acc
      else
        warning = %{
          type: :missing_label,
          node_type: :view,
          node_id: node_id,
          message: "Clickable :view is missing an accessible label or text content"
        }

        [warning | acc]
      end
    else
      acc
    end
  end

  defp check_missing_label(_type, _node_id, _visual, _events, _text_fn, _source, acc), do: acc

  defp check_contrast(type, node_id, visual, effective_bg, acc)
       when type in [:text, :text_input] do
    fg = Map.get(visual, :color)

    if opaque_enough?(fg) and opaque_enough?(effective_bg) do
      font_size = Map.get(visual, :font_size)
      font_weight = Map.get(visual, :font_weight)

      large_text? =
        is_number(font_size) and
          (font_size >= 18 or (font_size >= 14 and bold_weight?(font_weight)))

      required = if large_text?, do: 3.0, else: 4.5
      ratio = contrast_ratio(fg, effective_bg)

      if ratio < required do
        warning = %{
          type: :low_contrast,
          node_type: type,
          node_id: node_id,
          ratio: ratio,
          required: required,
          fg: fg,
          bg: effective_bg,
          message:
            "Contrast ratio #{Float.round(ratio, 2)}:1 is below WCAG AA minimum #{required}:1"
        }

        [warning | acc]
      else
        acc
      end
    else
      acc
    end
  end

  defp check_contrast(_type, _node_id, _visual, _effective_bg, acc), do: acc

  defp effective_background(visual, inherited_bg) do
    case Map.get(visual, :background_color) do
      {:rgba, _, _, _, a} = bg when is_number(a) and a > 0 -> bg
      _ -> inherited_bg
    end
  end

  defp opaque_enough?({:rgba, r, g, b, a})
       when is_number(r) and is_number(g) and is_number(b) and is_number(a) and a > 0,
       do: true

  defp opaque_enough?(_), do: false

  defp find_root_id(nodes) when map_size(nodes) == 0, do: nil

  defp find_root_id(nodes) do
    case Enum.find(nodes, fn {_id, entry} -> Map.get(entry, :parent_id) == nil end) do
      {id, _entry} -> id
      nil -> nodes |> Map.keys() |> Enum.min()
    end
  end

  # --- WCAG 2.1 Math ---

  defp relative_luminance(r, g, b) do
    0.2126 * linearize_channel(r) + 0.7152 * linearize_channel(g) + 0.0722 * linearize_channel(b)
  end

  defp linearize_channel(channel) do
    srgb =
      (channel / 255.0)
      |> max(0.0)
      |> min(1.0)

    if srgb <= 0.04045 do
      srgb / 12.92
    else
      :math.pow((srgb + 0.055) / 1.055, 2.4)
    end
  end
end
