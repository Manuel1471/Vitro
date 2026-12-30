defmodule Vitro.MotionNavTest do
  use ExUnit.Case, async: true

  alias Vitro.Animation
  alias Vitro.Animation.Spring
  alias Vitro.Animation.Tween
  alias Vitro.Desktop
  alias Vitro.Desktop.Clipboard
  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Reconciler
  alias Vitro.Router
  alias Vitro.VirtualList

  describe "Vitro.VirtualList" do
    test "computes visible_range in O(1) and renders only visible items for 100,000 items" do
      empty_range = VirtualList.visible_range(0, 40.0, 0.0, 400.0)
      assert empty_range.visible_count == 0
      assert empty_range.total_height == 0.0

      range = VirtualList.visible_range(100_000, 40.0, 20_000.0, 400.0, overscan: 3)
      assert range.total_height == 4_000_000.0
      # At scroll_y=20_000, first visible item is 500; with overscan 3 -> 497..513 (<= 20 items)
      assert range.start_index == 497
      assert range.end_index <= 515
      assert range.visible_count <= 20
      assert_in_delta range.offset_y, 497 * 40.0, 1.0e-4

      source = {100_000, fn idx -> "Item ##{idx}" end}

      sv =
        VirtualList.render(
          source,
          [item_height: 40.0, scroll_y: 20_000.0, viewport_height: 400.0, overscan: 2],
          fn item, idx -> Node.text(item, key: idx, height: 40.0) end
        )

      assert sv.type == :scroll_view
      assert sv.visual.content_height == 4_000_000.0

      {rstate, _ops, _dirty, _} = Reconciler.reconcile(Reconciler.new(), Node.window([], [sv]))
      # Only ~15-20 nodes total, NOT 100,000!
      assert map_size(rstate.nodes) < 30

      # List input also works
      sv_list =
        VirtualList.render(
          ["a", "b", "c"],
          [item_height: 30.0, scroll_y: 0.0, viewport_height: 300.0],
          fn item, idx -> Node.text(item, key: idx) end
        )

      assert sv_list.type == :scroll_view
    end
  end

  describe "Vitro.Animation" do
    test "evaluates easing curves, lerps numbers and RGBA colors, steps Tweens and settles Springs" do
      for curve <- [
            :linear,
            :ease_in,
            :ease_out,
            :ease_in_out,
            :ease_in_cubic,
            :ease_out_cubic,
            {:cubic_bezier, 0.25, 0.1, 0.25, 1.0}
          ] do
        assert_in_delta Animation.ease(curve, -0.5), 0.0, 1.0e-6
        assert_in_delta Animation.ease(curve, 0.0), 0.0, 1.0e-6
        assert_in_delta Animation.ease(curve, 1.0), 1.0, 1.0e-6
        assert_in_delta Animation.ease(curve, 1.5), 1.0, 1.0e-6
        mid = Animation.ease(curve, 0.5)
        assert mid >= 0.0 and mid <= 1.0
      end

      assert_in_delta Animation.lerp(10.0, 20.0, 0.25), 12.5, 1.0e-6

      assert {:rgba, 100, 150, 200, 255} =
               Animation.lerp({:rgba, 0, 100, 200, 255}, {:rgba, 200, 200, 200, 255}, 0.5)

      tw = Animation.tween(0.0, 100.0, 200.0, :linear)
      assert %Tween{} = tw
      refute Tween.done?(tw)
      assert_in_delta Tween.value(tw), 0.0, 1.0e-6

      tw_half = Tween.step(tw, 100.0)
      refute Tween.done?(tw_half)
      assert_in_delta Tween.value(tw_half), 50.0, 1.0e-6

      tw_done = Tween.step(tw_half, 150.0)
      assert Tween.done?(tw_done)
      assert_in_delta Tween.value(tw_done), 100.0, 1.0e-6

      spring = Animation.spring(0.0, target: 100.0, stiffness: 200.0, damping: 24.0)
      assert %Spring{} = spring
      refute Spring.settled?(spring)

      settled =
        Enum.reduce(1..300, spring, fn _, acc ->
          Spring.step(acc, 16.0)
        end)

      assert Spring.settled?(settled)
      assert_in_delta settled.position, 100.0, 0.1
    end
  end

  describe "Vitro.Router" do
    test "manages navigation stack with root guard" do
      r0 = Router.new(:home, %{tab: :all})
      assert Router.current(r0) == %{path: :home, params: %{tab: :all}}
      assert Router.depth(r0) == 1
      refute Router.can_pop?(r0)
      assert Router.pop(r0) == r0

      r1 = Router.push(r0, :detail, %{id: 42})
      assert Router.depth(r1) == 2
      assert Router.can_pop?(r1)
      assert Router.current(r1) == %{path: :detail, params: %{id: 42}}

      r2 = Router.replace(r1, :edit, %{id: 42})
      assert Router.depth(r2) == 2
      assert Router.current(r2) == %{path: :edit, params: %{id: 42}}

      r3 = Router.pop(r2)
      assert r3 == r0
    end
  end

  describe "Vitro.Desktop" do
    test "matches shortcuts, builds menus/dialogs, and exercises Clipboard.Memory" do
      mods = Desktop.modifiers([:ctrl, :shift])
      bindings = [Desktop.shortcut({?S, mods}, :save_as)]
      assert {:ok, :save_as} = Desktop.match_shortcut(bindings, ?S, mods)
      assert :error = Desktop.match_shortcut(bindings, ?S, 0)

      bar =
        Desktop.menu_bar([
          Desktop.menu("File", [
            Desktop.menu_item("Save", action: :save, shortcut: "Cmd+S"),
            Desktop.separator(),
            Desktop.menu_item("Quit", action: :quit)
          ])
        ])

      assert is_map(bar) or is_list(bar)

      assert is_map(Desktop.open_file_dialog(title: "Open"))
      assert is_map(Desktop.save_file_dialog(title: "Save"))
      assert is_map(Desktop.alert("Warning", message: "Unsaved changes"))

      {:ok, cb} = start_supervised(Clipboard.Memory)
      assert :ok = Clipboard.Memory.write(cb, "hello clipboard")
      assert {:ok, "hello clipboard"} = Clipboard.Memory.read(cb)
    end
  end

  describe "showcase application verification" do
    defp find_nodes_by_primitive(driver, primitive) do
      driver
      |> Memory.snapshot()
      |> Map.fetch!(:nodes)
      |> Map.values()
      |> Enum.filter(&(&1.primitive == primitive))
    end

    defp find_node_id_by_text(driver, text) do
      driver
      |> Memory.snapshot()
      |> Map.fetch!(:nodes)
      |> Enum.find_value(fn {id, n} ->
        if n.primitive == :text and n.props[:content] == text, do: id
      end)
    end

    test "examples/vitro_showcase.exs runs in Desktop (1120x720) and Mobile (402x874) across all 4 tabs" do
      Code.require_file("../../examples/vitro_showcase.exs", __DIR__)

      {:ok, driver} = start_supervised(Memory, id: :showcase_driver)

      {:ok, rt} =
        start_supervised(
          {Vitro.Runtime,
           app: VitroShowcaseApp,
           app_opts: [auto_refresh: false, store_path: nil, viewport: {1120.0, 720.0}],
           driver: driver,
           viewport: {1120.0, 720.0}},
          id: :showcase_rt
        )

      on_exit(fn ->
        if Process.alive?(rt) do
          st = Vitro.Runtime.app_state(rt)
          _ = Vitro.Telemetry.detach(st.telemetry_handler_id)
          if is_pid(st.store) and Process.alive?(st.store), do: GenServer.stop(st.store)
        end
      end)

      # Tab 1 (:live) in Desktop mode: mounts Canvas 2D binary commands
      assert Vitro.Runtime.render_count(rt) >= 1
      assert Vitro.Runtime.app_state(rt).active_tab == :live
      assert [canvas_node | _] = find_nodes_by_primitive(driver, :canvas)
      assert is_binary(canvas_node.props[:commands])
      assert byte_size(canvas_node.props[:commands]) > 0

      # Tab 2 (:data) 100k DataTable mounts O(1) virtualized rows (total window nodes bounded)
      data_tab_id = find_node_id_by_text(driver, "100k Dataset")
      assert is_integer(data_tab_id)

      :ok =
        Memory.simulate_event(driver, %Vitro.Protocol.Event{
          type: :pointer_down,
          node_id: data_tab_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      assert Vitro.Runtime.app_state(rt).active_tab == :data
      assert Memory.node_count(driver) < 250
      [sv | _] = find_nodes_by_primitive(driver, :scroll_view)
      assert length(sv.children) < 60

      # Tab 3 (:form) Form + DatePicker + ColorPicker
      form_tab_id = find_node_id_by_text(driver, "Forms & Controls")
      assert is_integer(form_tab_id)

      :ok =
        Memory.simulate_event(driver, %Vitro.Protocol.Event{
          type: :pointer_down,
          node_id: form_tab_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      assert Vitro.Runtime.app_state(rt).active_tab == :form
      assert length(find_nodes_by_primitive(driver, :text_input)) >= 3

      # Tab 4 (:otp) supervised Component crash recovery
      otp_tab_id = find_node_id_by_text(driver, "OTP & Store")
      assert is_integer(otp_tab_id)

      :ok =
        Memory.simulate_event(driver, %Vitro.Protocol.Event{
          type: :pointer_down,
          node_id: otp_tab_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      assert Vitro.Runtime.app_state(rt).active_tab == :otp
      assert is_integer(find_node_id_by_text(driver, "ResilientWorker"))

      kill_btn_id = find_node_id_by_text(driver, "Kill Component (Test OTP)")
      assert is_integer(kill_btn_id)

      :ok =
        Memory.simulate_event(driver, %Vitro.Protocol.Event{
          type: :pointer_down,
          node_id: kill_btn_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      # Allow supervisor restart + runtime rebind to settle
      Process.sleep(30)
      _ = Vitro.Runtime.render_count(rt)
      assert Process.alive?(rt)
      assert is_integer(find_node_id_by_text(driver, "ResilientWorker"))
      assert Vitro.Runtime.app_state(rt).crash_recoveries >= 1

      # Switch to Mobile viewport (402x874) via :window_resize and verify mobile layout mounts cleanly
      :ok =
        Memory.simulate_event(driver, %Vitro.Protocol.Event{
          type: :window_resize,
          node_id: 1,
          data: %{width: 402.0, height: 874.0}
        })

      assert Vitro.Runtime.app_state(rt).viewport == {402.0, 874.0}
      assert Memory.node_count(driver) > 10
    end
  end
end
