defmodule Vitro.Phase1IntegrationTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache

  defmodule CounterApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{count: 0}

    @impl true
    def render(state) do
      Node.window([title: "Counter", width: 400, height: 300, padding: 16, gap: 12], [
        Node.text("Count: #{state.count}", key: :display, font_size: 18.0),
        Node.view([key: :inc_btn, height: 40, on_click: :inc], [
          Node.text("+", key: :inc_label)
        ]),
        Node.view([key: :dec_btn, height: 40, on_click: :dec], [
          Node.text("-", key: :dec_label)
        ])
      ])
    end

    @impl true
    def handle_event(:inc, _ev, state), do: %{state | count: state.count + 1}
    def handle_event(:dec, _ev, state), do: %{state | count: state.count - 1}
    def handle_event(_tag, _ev, state), do: state
  end

  defmodule DynamicListApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{items: ["Alpha", "Beta", "Gamma"]}

    @impl true
    def render(state) do
      rows =
        Enum.map(state.items, fn item ->
          Node.view([key: {:row, item}, height: 30, direction: :row], [
            Node.text(item, key: {:label, item}),
            Node.view(key: {:del, item}, width: 24, height: 24, on_click: {:delete, item})
          ])
        end)

      Node.window([title: "List", width: 500, height: 400], [
        Node.scroll_view([key: :scroller, flex_grow: 1.0], rows)
      ])
    end

    @impl true
    def handle_event({:delete, item}, _ev, state) do
      %{state | items: List.delete(state.items, item)}
    end

    def handle_event(_tag, _ev, state), do: state

    @impl true
    def handle_info({:set_items, items}, state), do: %{state | items: items}
    def handle_info(_msg, state), do: state
  end

  defmodule FormApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{name: "", submitted: nil}

    @impl true
    def render(state) do
      Node.window([title: "Form", width: 500, height: 300], [
        Node.text_input(
          key: :name_field,
          value: state.name,
          placeholder: "Your name",
          height: 36,
          on_change: :name_changed
        ),
        Node.view(key: :submit_btn, height: 40, on_click: :submit),
        Node.text("Submitted: #{state.submitted || "none"}", key: :status)
      ])
    end

    @impl true
    def handle_event(:name_changed, %Event{data: %{text: text}}, state) do
      %{state | name: text}
    end

    def handle_event(:submit, _ev, state) do
      %{state | submitted: state.name}
    end

    def handle_event(_tag, _ev, state), do: state
  end

  defmodule LargeTreeApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{selected: 1, title_color: {:rgba, 255, 255, 255, 255}}

    @impl true
    def render(state) do
      # 1 window + 1 scroll_view + 200 views * (1 view + 4 text) = 1002 nodes
      rows =
        for i <- 1..200 do
          bg =
            if i == state.selected,
              do: {:rgba, 60, 120, 220, 255},
              else: {:rgba, 30, 30, 35, 255}

          Node.view([key: {:row, i}, height: 32, direction: :row, background_color: bg], [
            Node.text("Item #{i}", key: {:t1, i}, width: 80),
            Node.text("Desc #{i}", key: {:t2, i}, flex_grow: 1.0),
            Node.text("Tag", key: {:t3, i}, width: 40),
            Node.text("->", key: {:t4, i}, width: 20)
          ])
        end

      Node.window([title: "Large", width: 1024, height: 768], [
        Node.scroll_view([key: :list, flex_grow: 1.0], rows)
      ])
    end

    @impl true
    def handle_info({:select, i}, state), do: %{state | selected: i}
    def handle_info(_msg, state), do: state
  end

  defp find_id_by_prop(driver, key, val) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, n} -> if n.props[key] == val, do: id end)
  end

  test "full counter app end-to-end" do
    {:ok, driver} = start_supervised(Memory)
    {:ok, rt} = start_supervised({Runtime, app: CounterApp, driver: driver})

    assert is_integer(find_id_by_prop(driver, :content, "Count: 0"))
    inc_label_id = find_id_by_prop(driver, :content, "+")
    dec_label_id = find_id_by_prop(driver, :content, "-")

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: inc_label_id,
        data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
      })

    assert Runtime.app_state(rt).count == 1
    assert is_integer(find_id_by_prop(driver, :content, "Count: 1"))

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: dec_label_id,
        data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
      })

    assert Runtime.app_state(rt).count == 0
    assert is_integer(find_id_by_prop(driver, :content, "Count: 0"))
  end

  test "dynamic list app reorders and deletes keyed rows cleanly" do
    {:ok, driver} = start_supervised(Memory)
    {:ok, rt} = start_supervised({Runtime, app: DynamicListApp, driver: driver})

    beta_label_id = find_id_by_prop(driver, :content, "Beta")
    {:ok, beta_label} = Memory.get_node(driver, beta_label_id)
    {:ok, beta_row} = Memory.get_node(driver, beta_label.parent)
    del_btn_id = Enum.find(beta_row.children, &(&1 != beta_label_id))

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: del_btn_id,
        data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
      })

    assert Runtime.app_state(rt).items == ["Alpha", "Gamma"]
    assert find_id_by_prop(driver, :content, "Beta") == nil

    # Reorder remaining items via message
    gamma_id_before = find_id_by_prop(driver, :content, "Gamma")
    :ok = Runtime.send_app_message(rt, {:set_items, ["Gamma", "Alpha"]})
    assert Runtime.app_state(rt).items == ["Gamma", "Alpha"]
    assert find_id_by_prop(driver, :content, "Gamma") == gamma_id_before
  end

  test "form app handles text_changed and submit click" do
    {:ok, driver} = start_supervised(Memory)
    {:ok, rt} = start_supervised({Runtime, app: FormApp, driver: driver})

    input_id =
      driver
      |> Memory.snapshot()
      |> Map.fetch!(:nodes)
      |> Enum.find_value(fn {id, n} -> if n.primitive == :text_input, do: id end)

    status_id = find_id_by_prop(driver, :content, "Submitted: none")
    {:ok, win} = Memory.get_node(driver, 1)
    submit_btn_id = Enum.find(win.children, &(&1 not in [input_id, status_id]))

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :text_changed,
        node_id: input_id,
        data: %{text: "Ada Lovelace"}
      })

    :ok =
      Memory.simulate_event(driver, %Event{
        type: :pointer_down,
        node_id: submit_btn_id,
        data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
      })

    assert Runtime.app_state(rt) == %{name: "Ada Lovelace", submitted: "Ada Lovelace"}
    assert is_integer(find_id_by_prop(driver, :content, "Submitted: Ada Lovelace"))
  end

  test "1,000-node tree partial update flows end-to-end quickly and accurately" do
    cache_name = :"phase1_integ_cache_#{System.unique_integer([:positive])}"
    {:ok, _} = start_supervised({Cache, name: cache_name})
    {:ok, driver} = start_supervised({Memory, text_cache: cache_name})

    {:ok, rt} =
      start_supervised({
        Runtime,
        app: LargeTreeApp, driver: driver, text_cache: cache_name, viewport: {1024.0, 768.0}
      })

    assert Memory.node_count(driver) == 1002

    # Warm partial update changing selected row (visual-only diff)
    t0 = System.monotonic_time(:microsecond)
    :ok = Runtime.send_app_message(rt, {:select, 42})
    assert Runtime.app_state(rt).selected == 42
    elapsed_us = System.monotonic_time(:microsecond) - t0

    assert Memory.node_count(driver) == 1002
    assert length(Memory.batch_history(driver)) == 2
    assert elapsed_us < 100_000
  end
end
