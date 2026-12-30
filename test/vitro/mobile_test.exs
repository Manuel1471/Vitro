defmodule Vitro.MobileTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.Android
  alias Vitro.Driver.IOS
  alias Vitro.Mobile.Gesture
  alias Vitro.Mobile.Lifecycle
  alias Vitro.Protocol
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  describe "Vitro.Mobile.Lifecycle" do
    test "manages lifecycle state transitions, orientation, safe_area, keyboard, and usable_viewport" do
      lc = Lifecycle.new()
      assert lc.state == :active
      assert lc.orientation == :portrait
      assert lc.memory_warnings == 0

      lc =
        lc
        |> Lifecycle.transition(:inactive)
        |> Lifecycle.transition(:background)
        |> Lifecycle.transition(:suspended)
        |> Lifecycle.transition(:memory_warning)
        |> Lifecycle.transition(:memory_warning)
        |> Lifecycle.transition(:active)
        |> Lifecycle.set_orientation(:landscape)
        |> Lifecycle.set_safe_area({44.0, 16.0, 34.0, 16.0})
        |> Lifecycle.set_keyboard_height(260.0)

      assert lc.state == :active
      assert lc.orientation == :landscape
      assert lc.memory_warnings == 2

      # Width: 844 - 16 - 16 = 812; Height: 390 - 44 - 34 - 260 = 52
      {uw, uh} = Lifecycle.usable_viewport(lc, {844.0, 390.0})
      assert_in_delta uw, 812.0, 1.0e-4
      assert_in_delta uh, 52.0, 1.0e-4

      # Clamps safely to 0.0 when keyboard exceeds viewport
      {cw, ch} =
        Lifecycle.usable_viewport(Lifecycle.set_keyboard_height(lc, 1000.0), {844.0, 390.0})

      assert cw >= 0.0
      assert ch == 0.0
    end
  end

  describe "Vitro.Mobile.Gesture" do
    test "recognizes tap, double_tap, long_press, pan, 4-direction swipe, and 2-finger pinch" do
      g = Gesture.new()

      # Single tap
      {g, []} = Gesture.handle_touch(g, {:down, 1, 100.0, 100.0, 0})
      {g, g_tap} = Gesture.handle_touch(g, {:up, 1, 102.0, 101.0, 80})
      assert [{:tap, %{x: _, y: _}}] = g_tap

      # Second quick tap within double_tap_ms -> emits double_tap
      {g, []} = Gesture.handle_touch(g, {:down, 1, 101.0, 100.0, 180})
      {g, g_dbl} = Gesture.handle_touch(g, {:up, 1, 101.0, 100.0, 220})
      assert Enum.any?(g_dbl, &match?({:double_tap, %{x: _, y: _}}, &1))

      # Long press
      {g, []} = Gesture.handle_touch(g, {:down, 2, 50.0, 50.0, 1000})
      {g, g_lp} = Gesture.handle_touch(g, {:up, 2, 51.0, 51.0, 1650})
      assert [{:long_press, %{duration_ms: d}}] = g_lp
      assert d >= 500

      # Pan + Swipes in all 4 directions
      for {dx, dy, expected_dir} <- [
            {80.0, 5.0, :right},
            {-80.0, 5.0, :left},
            {5.0, 80.0, :down},
            {5.0, -80.0, :up}
          ] do
        {g, []} = Gesture.handle_touch(g, {:down, 3, 200.0, 200.0, 2000})
        {g, pan_events} = Gesture.handle_touch(g, {:move, 3, 200.0 + dx, 200.0 + dy, 2050})
        assert Enum.any?(pan_events, &match?({:pan, %{dx: _, dy: _, x: _, y: _}}, &1))

        {_g_after, up_events} = Gesture.handle_touch(g, {:up, 3, 200.0 + dx, 200.0 + dy, 2100})
        assert Enum.any?(up_events, &match?({:swipe, %{direction: ^expected_dir}}, &1))
      end

      # 2-finger pinch (initial distance 100 -> new distance 200 => scale ~2.0)
      g_pinch = Gesture.new()
      {g_pinch, []} = Gesture.handle_touch(g_pinch, {:down, 10, 100.0, 100.0, 3000})
      {g_pinch, []} = Gesture.handle_touch(g_pinch, {:down, 11, 200.0, 100.0, 3000})
      {g_pinch, pinch_evs} = Gesture.handle_touch(g_pinch, {:move, 11, 300.0, 100.0, 3016})
      assert [{:pinch, %{scale: scale, center: {cx, cy}}}] = pinch_evs
      assert_in_delta scale, 2.0, 0.05
      assert_in_delta cx, 200.0, 1.0
      assert_in_delta cy, 100.0, 1.0

      # Cancel cleans up active touch
      {g_pinch, []} = Gesture.handle_touch(g_pinch, {:cancel, 10})
      {_g_pinch, []} = Gesture.handle_touch(g_pinch, {:cancel, 11})
    end
  end

  describe "Vitro.Driver.IOS, Vitro.Driver.Android, and native mobile assets" do
    test "IOS and Android drivers implement Vitro.Driver in simulator/headless mode" do
      batch = Protocol.encode_batch!([{:create_node, 1, :window}, {:commit_batch, 1}])
      queries = [Query.new(text: "Mobile", font_size: 15.0)]

      for {mod, id} <- [{IOS, :ios_drv}, {Android, :android_drv}] do
        {:ok, drv} = start_supervised(mod, id: id)
        assert :ok = mod.apply_batch(drv, batch)
        assert {:ok, [%Result{} = res]} = mod.measure_text(drv, queries)
        assert res.width > 0.0
        assert :ok = mod.subscribe(drv, self())
        assert :ok = mod.unsubscribe(drv, self())
      end
    end

    test "native iOS and Android C/Obj-C sources and build scripts exist" do
      root = Path.expand("../..", __DIR__)

      for rel <- [
            "c_src/ios/uikit_driver.h",
            "c_src/ios/uikit_driver.m",
            "c_src/ios/build_ios.sh",
            "c_src/android/android_driver.h",
            "c_src/android/android_driver.c",
            "c_src/android/build_android.sh"
          ] do
        path = Path.join(root, rel)
        assert File.regular?(path), "expected #{rel} to exist"
        assert byte_size(File.read!(path)) > 0
      end
    end
  end
end
