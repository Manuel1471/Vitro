defmodule Vitro.RuntimeTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.TextMetrics.Cache

  defmodule CounterComponent do
    use Vitro.Component

    @impl true
    def init(props) do
      if pid = props[:notify_pid], do: send(pid, {:comp_init, props[:id], self()})
      %{count: Map.get(props, :initial, 0), crashed_once: false}
    end

    @impl true
    def render(state, props) do
      Node.view([key: {:comp_view, props[:id]}, height: 40], [
        Node.text("Count #{state.count}", key: {:comp_text, props[:id]}),
        Node.view(
          key: {:comp_btn, props[:id]},
          on_click: {:inc, props[:id]},
          height: 20
        )
      ])
    end

    @impl true
    def handle_event({:inc, _id}, _ev, state) do
      %{state | count: state.count + 1}
    end

    def handle_event(_tag, _ev, state), do: state

    @impl true
    def handle_info({:set_count, n}, state) do
      %{state | count: n}
    end

    def handle_info(:boom, _state) do
      raise "intentional component crash"
    end

    def handle_info(_msg, state), do: state
  end

  defmodule TestApp do
    use Vitro.App

    @impl true
    def init(opts) do
      %{
        clicks: 0,
        last_event: nil,
        last_info: nil,
        show_comp: Keyword.get(opts, :show_comp, true),
        comp_notify: Keyword.get(opts, :comp_notify),
        focused_log: [],
        resizes: []
      }
    end

    @impl true
    def render(state) do
      children = [
        Node.view([key: :parent_box, on_click: :parent_clicked, on_key_down: :parent_key], [
          Node.view([key: :inner_box], [
            Node.text("Clicks: #{state.clicks}", key: :click_label, on_click: :child_clicked)
          ]),
          Node.text_input(
            key: :name_input,
            value: "",
            on_focus: :input_focused,
            on_blur: :input_blurred,
            on_key_down: :input_key_down
          )
        ])
      ]

      children =
        if state.show_comp do
          children ++
            [
              Node.component(CounterComponent, :c1, %{
                id: :c1,
                initial: 10,
                notify_pid: state.comp_notify
              })
            ]
        else
          children
        end

      Node.window([key: :root_win, title: "Runtime Test", on_resize: :resized], children)
    end

    @impl true
    def handle_event(:child_clicked, ev, state) do
      %{state | clicks: state.clicks + 1, last_event: {:child_clicked, ev.node_id}}
    end

    def handle_event(:parent_clicked, ev, state) do
      %{state | clicks: state.clicks + 10, last_event: {:parent_clicked, ev.node_id}}
    end

    def handle_event(:input_focused, ev, state) do
      %{state | focused_log: [:focused | state.focused_log], last_event: {:focused, ev.node_id}}
    end

    def handle_event(:input_blurred, ev, state) do
      %{state | focused_log: [:blurred | state.focused_log], last_event: {:blurred, ev.node_id}}
    end

    def handle_event(:input_key_down, ev, state) do
      %{state | last_event: {:input_key_down, ev.data.key_code}}
    end

    def handle_event(:resized, ev, state) do
      %{state | resizes: [{ev.data.width, ev.data.height} | state.resizes]}
    end

    def handle_event(_tag, _ev, state), do: state

    @impl true
    def handle_info({:set_show_comp, flag}, state) do
      %{state | show_comp: flag}
    end

    def handle_info(msg, state) do
      %{state | last_info: msg}
    end
  end

  defp find_node_id_by_prop(driver, key, value) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if Map.get(node.props, key) == value, do: id
    end)
  end

  defp find_node_id_by_primitive(driver, primitive) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if node.primitive == primitive, do: id
    end)
  end

  describe "App lifecycle, event bubbling, focus, and window_resize" do
    test "mounts app, routes events with bubbling, tracks focus for key events, and relayouts on window_resize" do
      {:ok, driver} = start_supervised(Memory)

      {:ok, runtime} =
        start_supervised({
          Runtime,
          app: TestApp,
          app_opts: [show_comp: false],
          driver: driver,
          viewport: {800.0, 600.0},
          frame_interval_ms: 0
        })

      assert Runtime.render_count(runtime) >= 1
      assert Memory.node_count(driver) > 0

      text_id = find_node_id_by_prop(driver, :content, "Clicks: 0")
      assert is_integer(text_id)
      {:ok, text_node} = Memory.get_node(driver, text_id)
      inner_box_id = text_node.parent
      {:ok, inner_box} = Memory.get_node(driver, inner_box_id)
      parent_box_id = inner_box.parent

      # Direct click on text node invokes :child_clicked
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :pointer_down,
                 node_id: text_id,
                 data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
               })

      # Allow event roundtrip to finish cleanly via synchronous call
      state1 = Runtime.app_state(runtime)
      assert state1.clicks == 1
      assert state1.last_event == {:child_clicked, text_id}

      # Click on inner_box (which has NO :on_click) bubbles up to parent_box (:parent_clicked)
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :pointer_down,
                 node_id: inner_box_id,
                 data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
               })

      state2 = Runtime.app_state(runtime)
      assert state2.clicks == 11
      assert state2.last_event == {:parent_clicked, inner_box_id}
      refute state2.last_event == {:parent_clicked, parent_box_id} or false

      # Focus tracking and key routing when ev.node_id == 0
      input_id = find_node_id_by_primitive(driver, :text_input)
      assert is_integer(input_id)
      assert Runtime.focused_node(runtime) == nil

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :focus_changed,
                 node_id: input_id,
                 data: %{focused: true}
               })

      assert Runtime.focused_node(runtime) == input_id

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :key_down,
                 node_id: 0,
                 data: %{key_code: 65, modifiers: 0, text: "A"}
               })

      assert Runtime.app_state(runtime).last_event == {:input_key_down, 65}

      # Blur clears focused_node
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :focus_changed,
                 node_id: input_id,
                 data: %{focused: false}
               })

      assert Runtime.focused_node(runtime) == nil

      # Window resize updates viewport and forces relayout
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :window_resize,
                 node_id: 1,
                 data: %{width: 1024.0, height: 768.0}
               })

      assert [{1024.0, 768.0} | _] = Runtime.app_state(runtime).resizes
      {:ok, root_win} = Memory.get_node(driver, 1)
      assert root_win.frame == {0.0, 0.0, 1024.0, 768.0}
    end
  end

  describe "frame coalescing and flush/1" do
    test "coalesces multiple updates within frame_interval_ms and flushes immediately on flush/1" do
      {:ok, driver} = start_supervised(Memory)

      {:ok, runtime} =
        start_supervised({
          Runtime,
          app: TestApp, app_opts: [show_comp: false], driver: driver, frame_interval_ms: 200
        })

      initial_renders = Runtime.render_count(runtime)
      text_id = find_node_id_by_prop(driver, :content, "Clicks: 0")

      for _ <- 1..5 do
        :ok =
          Memory.simulate_event(driver, %Event{
            type: :pointer_down,
            node_id: text_id,
            data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
          })
      end

      # App state updated immediately, but render is coalesced
      assert Runtime.app_state(runtime).clicks == 5
      assert Runtime.render_count(runtime) == initial_renders

      # flush/1 forces immediate coalesced render (only +1 render for all 5 events!)
      assert :ok = Runtime.flush(runtime)
      assert Runtime.render_count(runtime) == initial_renders + 1
      assert is_integer(find_node_id_by_prop(driver, :content, "Clicks: 5"))
    end
  end

  describe "stateful Vitro.Component lifecycle, crash recovery, and unmount" do
    test "mounts component, routes events, recovers from crash, and terminates server on unmount" do
      {:ok, driver} = start_supervised(Memory)
      {:ok, cache} = start_supervised(Cache)

      {:ok, runtime} =
        start_supervised({
          Runtime,
          app: TestApp,
          app_opts: [show_comp: true, comp_notify: self()],
          driver: driver,
          text_cache: cache,
          frame_interval_ms: 0
        })

      assert_receive {:comp_init, :c1, comp_pid1}
      assert {:ok, ^comp_pid1} = Runtime.component_pid(runtime, :c1)
      assert is_integer(find_node_id_by_prop(driver, :content, "Count 10"))

      # Click the component button -> routes to CounterComponent.handle_event
      # Wait: button is the sibling of "Count 10" inside comp_view
      text_id = find_node_id_by_prop(driver, :content, "Count 10")
      {:ok, text_node} = Memory.get_node(driver, text_id)
      {:ok, comp_view} = Memory.get_node(driver, text_node.parent)
      btn_id = Enum.find(comp_view.children, &(&1 != text_id))

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :pointer_down,
                 node_id: btn_id,
                 data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
               })

      # Sync with runtime
      _ = Runtime.render_count(runtime)
      assert is_integer(find_node_id_by_prop(driver, :content, "Count 11"))

      # Direct info message to ComponentServer updates its state and triggers subtree re-render
      send(comp_pid1, {:set_count, 42})
      assert %{state: %{count: 42}} = Vitro.Runtime.ComponentServer.get_state(comp_pid1)
      _ = Runtime.render_count(runtime)
      assert is_integer(find_node_id_by_prop(driver, :content, "Count 42"))

      # Plain message sent to Runtime PID forwards to app.handle_info/2
      send(runtime, {:ping_app, 123})
      assert Runtime.app_state(runtime).last_info == {:ping_app, 123}

      # Crash the ComponentServer and verify DynamicSupervisor restarts it + Runtime heals UI!
      Process.exit(comp_pid1, :kill)
      assert_receive {:comp_init, :c1, comp_pid2}, 1_000
      assert comp_pid2 != comp_pid1

      # Wait for Runtime to process {:vitro_component_ready, :c1, comp_pid2} and re-render
      _ = Runtime.render_count(runtime)
      assert {:ok, ^comp_pid2} = Runtime.component_pid(runtime, :c1)
      assert Process.alive?(runtime)
      # Restarts with fresh init state (Count 10)
      assert is_integer(find_node_id_by_prop(driver, :content, "Count 10"))

      # Unmount the component via app message -> terminates ComponentServer cleanly
      ref2 = Process.monitor(comp_pid2)
      assert :ok = Runtime.send_app_message(runtime, {:set_show_comp, false})
      assert_receive {:DOWN, ^ref2, :process, ^comp_pid2, _reason}, 1_000
      assert :error = Runtime.component_pid(runtime, :c1)
      assert find_node_id_by_prop(driver, :content, "Count 10") == nil
    end
  end
end
