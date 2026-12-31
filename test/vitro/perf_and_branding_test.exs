defmodule Vitro.PerfAndBrandingTest do
  use ExUnit.Case, async: true

  import Vitro.UI

  alias Vitro.Driver.Linux
  alias Vitro.Driver.MacOS
  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Driver.Memory
  alias Vitro.Driver.Windows
  alias Vitro.Layout
  alias Vitro.Precompiled
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.Reconciler
  alias Vitro.Runtime
  alias Vitro.Telemetry
  alias Vitro.TextMetrics.Cache
  alias Vitro.TextMetrics.MonospaceMeasurer
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  defmodule CountingMeasurer do
    @behaviour Vitro.TextMetrics.Measurer

    @impl true
    def measure_batch(queries) when is_list(queries) do
      if pid = Process.get(:counting_measurer_pid) do
        send(pid, {:measured, queries})
      end

      MonospaceMeasurer.measure_batch(queries)
    end
  end

  defmodule PlainApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{count: 0}

    @impl true
    def render(state) do
      window([key: :root, title: "Plain"], [
        column([key: :col, padding: 12.0, gap: 8.0], [
          text("Count: #{state.count}", key: :counter, font_size: 14.0),
          box(key: :inc_btn, width: 80.0, height: 32.0, on_click: :inc)
        ])
      ])
    end

    @impl true
    def handle_event(:inc, _event, state), do: %{state | count: state.count + 1}
    def handle_event(_tag, _event, state), do: state
  end

  defmodule ChildComp do
    use Vitro.Component

    @impl true
    def init(_props), do: %{clicks: 0}

    @impl true
    def render(state, _props) do
      box([key: :comp_box, width: 60.0, height: 30.0, on_click: :comp_click], [
        text("Comp #{state.clicks}", key: :comp_txt, font_size: 12.0)
      ])
    end

    @impl true
    def handle_event(:comp_click, _event, state), do: %{state | clicks: state.clicks + 1}
    def handle_event(_tag, _event, state), do: state
  end

  defmodule ToggleComponentApp do
    use Vitro.App

    @impl true
    def init(opts), do: %{show_comp?: Keyword.get(opts, :show_comp?, true)}

    @impl true
    def render(state) do
      children =
        if state.show_comp? do
          [component(ChildComp, id: :child_1, key: :child_1)]
        else
          [text("No component", key: :fallback_txt, font_size: 12.0)]
        end

      window([key: :root, title: "Toggle"], [
        column([key: :col, padding: 8.0], children)
      ])
    end

    @impl true
    def handle_info(:toggle_comp, state), do: %{state | show_comp?: not state.show_comp?}
    def handle_info(_msg, state), do: state
  end

  describe "zero-copy iodata validation and branding options across native drivers" do
    test "MacOS, Linux, and Windows drivers accept nested iodata, reject invalid iodata, and store :app_name/:app_icon" do
      {:ok, encoded_iodata} =
        Protocol.encode_batch([{:create_node, 1, :window}, {:commit_batch, 1}])

      assert is_list(encoded_iodata)
      nested_iodata = [["VTR", 1], [<<0, 0, 0, 0>>], encoded_iodata]

      for {mod, id} <- [
            {MacOS, :macos_iodata_drv},
            {Linux, :linux_iodata_drv},
            {Windows, :windows_iodata_drv}
          ] do
        {:ok, drv} =
          start_supervised(
            {mod,
             launch_host: false, app_name: "Vitro Branded", app_icon: "sf:bolt.fill:#38BDF8"},
            id: id
          )

        state = :sys.get_state(drv)
        assert state.app_name == "Vitro Branded"
        assert state.app_icon == "sf:bolt.fill:#38BDF8"

        # Valid binary and nested iodata pass validation and reach the port check
        assert {:error, :host_not_running} = mod.apply_batch(drv, "VTR" <> <<1, 0::32>>)
        assert {:error, :host_not_running} = mod.apply_batch(drv, encoded_iodata)
        assert {:error, :host_not_running} = mod.apply_batch(drv, nested_iodata)

        # Non-iodata values are rejected immediately with {:error, :invalid_iodata}
        for bad <- [:not_iodata, 123, 3.14, %{bad: true}, {:tuple}] do
          assert {:error, :invalid_iodata} = mod.apply_batch(drv, bad)
        end
      end
    end
  end

  describe "Vitro.TextMetrics.Cache.handle/1 lock-free lookup" do
    test "operates lock-free on an unnamed PID cache even while the GenServer is suspended" do
      {:ok, cache_pid} =
        start_supervised({Cache, measurer: MonospaceMeasurer, max_entries: 64},
          id: :unnamed_cache
        )

      # Ensure cache process is unnamed
      assert {:registered_name, []} = Process.info(cache_pid, :registered_name)

      handle = Cache.handle(cache_pid)
      assert %Cache.Handle{server_pid: ^cache_pid} = handle

      q1 = Query.new(text: "Lock-free ETS", font_size: 14.0, font_weight: :regular)
      q2 = Query.new(text: "Unnamed PID Cache", font_size: 16.0, font_weight: :bold)

      [expected_1, expected_2] = MonospaceMeasurer.measure_batch([q1, q2])

      # Suspend the GenServer so any GenServer.call would block/timeout
      :sys.suspend(cache_pid)

      try do
        # Miss then hit on single measure
        assert Cache.measure(handle, q1) == expected_1
        assert Cache.measure(handle, q1) == expected_1

        # Batch with mixed hit + miss + duplicate miss
        assert Cache.measure_batch(handle, [q1, q2, q2]) == [expected_1, expected_2, expected_2]

        # Subsequent full-hit batch
        assert Cache.measure_batch(handle, [q2, q1]) == [expected_2, expected_1]

        assert %{size: 2, hits: 4, misses: 3} = Cache.stats(handle)
      after
        :sys.resume(cache_pid)
      end
    end
  end

  describe "Vitro.Runtime node_owners skip and Vitro.Layout non-text dirty skip" do
    test "Vitro.Runtime skips node_owners construction in O(1) when 0 components are mounted" do
      {:ok, driver} = start_supervised(Memory, id: :plain_runtime_drv)

      {:ok, rt} =
        start_supervised({Runtime, app: PlainApp, driver: driver, viewport: {800.0, 600.0}},
          id: :plain_runtime
        )

      st0 = :sys.get_state(rt)
      assert map_size(st0.components) == 0
      assert st0.node_owners == %{}

      # Trigger an event-driven re-render with 0 mounted components
      inc_id =
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.find_value(fn {id, n} ->
          if n.primitive == :view and match?({_, _, 80.0, 32.0}, n.frame), do: id
        end)

      assert is_integer(inc_id)

      :ok =
        Memory.simulate_event(driver, %Event{
          type: :pointer_down,
          node_id: inc_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      st1 = :sys.get_state(rt)
      assert st1.render_count >= 2
      assert st1.app_state.count == 1
      assert map_size(st1.components) == 0
      assert st1.node_owners == %{}

      # Verify node_owners populates when a component IS mounted and clears when unmounted
      {:ok, toggle_drv} = start_supervised(Memory, id: :toggle_comp_drv)

      {:ok, toggle_rt} =
        start_supervised(
          {Runtime,
           app: ToggleComponentApp,
           app_opts: [show_comp?: true],
           driver: toggle_drv,
           viewport: {800.0, 600.0}},
          id: :toggle_comp_rt
        )

      mounted_state = :sys.get_state(toggle_rt)
      assert map_size(mounted_state.components) == 1
      assert map_size(mounted_state.node_owners) > 0

      assert Enum.all?(
               Map.values(mounted_state.node_owners),
               &(&1 == Map.keys(mounted_state.components) |> hd())
             )

      :ok = Runtime.send_app_message(toggle_rt, :toggle_comp)

      unmounted_state = :sys.get_state(toggle_rt)
      assert map_size(unmounted_state.components) == 0
      assert unmounted_state.node_owners == %{}
    end

    test "Vitro.Layout skips prewarm_text_metrics when dirty nodes are non-text and viewport is unchanged" do
      Process.put(:counting_measurer_pid, self())

      try do
        tree_1 =
          window([key: :root, padding: 10.0, gap: 8.0, align: :start], [
            box(
              key: :panel,
              width: 120.0,
              height: 40.0,
              background_color: {:rgba, 20, 30, 40, 255}
            ),
            text("Static Label", key: :label, font_size: 14.0)
          ])

        rec = Reconciler.new()
        lay = Layout.new()
        {rec, _ops, dirty_1, _events} = Reconciler.reconcile(rec, tree_1)

        {lay, _frames_1} =
          Layout.compute(lay, rec.nodes, rec.root_id,
            viewport: {800.0, 600.0},
            dirty_ids: dirty_1,
            measurer: CountingMeasurer
          )

        assert_receive {:measured, [%Query{text: "Static Label"}]}

        # Update only the non-text :panel node's layout prop (width) so it enters dirty_2
        tree_2 =
          window([key: :root, padding: 10.0, gap: 8.0, align: :start], [
            box(
              key: :panel,
              width: 140.0,
              height: 40.0,
              background_color: {:rgba, 60, 70, 80, 255}
            ),
            text("Static Label", key: :label, font_size: 14.0)
          ])

        {rec, _ops, dirty_2, _events} = Reconciler.reconcile(rec, tree_2)
        assert MapSet.size(dirty_2) == 1
        [panel_id] = MapSet.to_list(dirty_2)
        assert rec.nodes[panel_id].type == :view

        {lay, frames_2} =
          Layout.compute(lay, rec.nodes, rec.root_id,
            viewport: {800.0, 600.0},
            dirty_ids: dirty_2,
            measurer: CountingMeasurer
          )

        # Must not call measurer when only non-text node is dirty and viewport is unchanged
        refute_receive {:measured, _}
        assert [{^panel_id, panel_box}] = frames_2
        assert panel_box.width == 140.0

        # Updating the :text node itself triggers measurement and updates its frame
        tree_3 =
          window([key: :root, padding: 10.0, gap: 8.0, align: :start], [
            box(
              key: :panel,
              width: 140.0,
              height: 40.0,
              background_color: {:rgba, 60, 70, 80, 255}
            ),
            text("Line 1\nLine 2\nMuch Longer Dynamic Label", key: :label, font_size: 14.0)
          ])

        {rec, _ops, dirty_3, _events} = Reconciler.reconcile(rec, tree_3)

        {lay, frames_3} =
          Layout.compute(lay, rec.nodes, rec.root_id,
            viewport: {800.0, 600.0},
            dirty_ids: dirty_3,
            measurer: CountingMeasurer
          )

        assert_receive {:measured, [%Query{text: "Line 1\nLine 2\nMuch Longer Dynamic Label"}]}
        assert [{_label_id, label_box}] = frames_3
        assert label_box.width > 100.0
        assert label_box.height > 30.0

        # Non-text dirty node + viewport change still recomputes accurately without stale skip
        tree_4 =
          window([key: :root, padding: 10.0, gap: 8.0, align: :start], [
            box(
              key: :panel,
              width: 140.0,
              height: 40.0,
              background_color: {:rgba, 60, 70, 80, 255}
            ),
            text("Line 1\nLine 2\nMuch Longer Dynamic Label", key: :label, font_size: 14.0)
          ])

        {rec, _ops, dirty_4, _events} = Reconciler.reconcile(rec, tree_4)

        {lay, frames_4} =
          Layout.compute(lay, rec.nodes, rec.root_id,
            viewport: {960.0, 640.0},
            dirty_ids: dirty_4,
            measurer: CountingMeasurer
          )

        assert lay.constraints[rec.root_id] == {960.0, 640.0}
        assert Enum.any?(frames_4, fn {id, box} -> id == rec.root_id and box.width == 960.0 end)
      after
        Process.delete(:counting_measurer_pid)
      end
    end
  end

  describe "Vitro.Precompiled.ensure_installed/1" do
    test "extracts valid .tar.gz with matching SHA-256 and rejects :checksum_mismatch" do
      tmp_root =
        Path.join(System.tmp_dir!(), "vitro_qa_precompiled_#{System.unique_integer([:positive])}")

      src_dir = Path.join(tmp_root, "src")
      priv_ok = Path.join(tmp_root, "priv_ok")
      priv_bad = Path.join(tmp_root, "priv_bad")
      File.mkdir_p!(src_dir)
      on_exit(fn -> File.rm_rf!(tmp_root) end)

      triple = Precompiled.target_triple()
      artifacts = Precompiled.required_artifacts(triple)

      tar_entries =
        Enum.map(artifacts, fn name ->
          path = Path.join(src_dir, name)
          payload = "binary-payload-for-#{name}"
          File.write!(path, payload)
          {String.to_charlist(name), String.to_charlist(path)}
        end)

      tar_path = Path.join(tmp_root, Precompiled.artifact_filename("0.1.0", triple))
      assert :ok = :erl_tar.create(String.to_charlist(tar_path), tar_entries, [:compressed])
      assert {:ok, valid_sha} = Precompiled.sha256_file(tar_path)

      # Valid SHA-256 extracts all required artifacts into priv_ok
      assert {:ok, %{status: :installed, artifacts: installed_paths}} =
               Precompiled.ensure_installed(
                 priv_dir: priv_ok,
                 triple: triple,
                 version: "0.1.0",
                 expected_sha256: valid_sha,
                 downloader: fn _url, dest_path ->
                   File.cp!(tar_path, dest_path)
                   :ok
                 end
               )

      assert length(installed_paths) == length(artifacts)

      for name <- artifacts do
        extracted = Path.join(priv_ok, name)
        assert File.regular?(extracted)
        assert File.read!(extracted) == "binary-payload-for-#{name}"
      end

      # Second call reports :already_installed without calling downloader
      assert {:ok, %{status: :already_installed}} =
               Precompiled.ensure_installed(
                 priv_dir: priv_ok,
                 triple: triple,
                 version: "0.1.0",
                 downloader: fn _url, _dest_path ->
                   flunk("downloader should not be invoked when already installed")
                 end
               )

      # Mismatched SHA-256 fails and does not extract into priv_bad
      bad_sha = String.duplicate("f", 64)

      assert {:error, :checksum_mismatch} =
               Precompiled.ensure_installed(
                 priv_dir: priv_bad,
                 triple: triple,
                 version: "0.1.0",
                 expected_sha256: bad_sha,
                 downloader: fn _url, dest_path ->
                   File.cp!(tar_path, dest_path)
                   :ok
                 end
               )

      refute Precompiled.installed?(priv_dir: priv_bad, triple: triple)
    end
  end

  describe "examples/vitro_showcase.exs live app_name and app_icon" do
    test "renders app_name/app_icon on root :window and updates them via events" do
      Code.require_file("../../examples/vitro_showcase.exs", __DIR__)

      {:ok, driver} = start_supervised(Memory, id: :showcase_branding_driver)

      {:ok, rt} =
        start_supervised(
          {Runtime,
           app: VitroShowcaseApp,
           app_opts: [
             auto_refresh: false,
             store_path: nil,
             viewport: {1120.0, 720.0},
             app_name: "QA Studio",
             app_icon: "sf:bolt.fill:#38BDF8"
           ],
           driver: driver,
           viewport: {1120.0, 720.0}},
          id: :showcase_branding_rt
        )

      on_exit(fn ->
        if Process.alive?(rt) do
          st = Runtime.app_state(rt)
          _ = Telemetry.detach(st.telemetry_handler_id)
          if is_pid(st.store) and Process.alive?(st.store), do: GenServer.stop(st.store)
        end
      end)

      window_node = fn ->
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Map.values()
        |> Enum.find(&(&1.primitive == :window))
      end

      win0 = window_node.()
      assert win0.props[:app_name] == "QA Studio"
      assert win0.props[:app_icon] == "sf:bolt.fill:#38BDF8"

      # Navigate to Forms & Controls tab
      form_tab_id =
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.find_value(fn {id, n} ->
          if n.primitive == :text and n.props[:content] == "Forms & Controls", do: id
        end)

      assert is_integer(form_tab_id)

      :ok =
        Memory.simulate_event(driver, %Event{
          type: :pointer_down,
          node_id: form_tab_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      assert Runtime.app_state(rt).active_tab == :form

      # Find the app_name text_input and update app_name live
      name_input_id =
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.find_value(fn {id, n} ->
          if n.primitive == :text_input and n.props[:value] == "QA Studio", do: id
        end)

      assert is_integer(name_input_id)

      :ok =
        Memory.simulate_event(driver, %Event{
          type: :text_changed,
          node_id: name_input_id,
          data: %{text: "Vitro Studio"}
        })

      # Click the "Flame" icon preset button
      flame_btn_id =
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.find_value(fn {id, n} ->
          if n.primitive == :text and n.props[:content] == "Flame", do: id
        end)

      assert is_integer(flame_btn_id)

      :ok =
        Memory.simulate_event(driver, %Event{
          type: :pointer_down,
          node_id: flame_btn_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })

      state = Runtime.app_state(rt)
      assert state.app_name == "Vitro Studio"
      assert state.app_icon == "sf:flame.fill:#F97316"

      win1 = window_node.()
      assert win1.props[:app_name] == "Vitro Studio"
      assert win1.props[:app_icon] == "sf:flame.fill:#F97316"
    end
  end

  describe "macOS CoreText NIF font cache throughput and host CLI" do
    @tag :macos
    test "measures 100 queries across repeated font specs quickly and vitro_macos_host --version exits 0" do
      assert NIF.loaded?() == true

      font_specs = [
        {"system", 12.0, :regular},
        {"system", 14.0, :bold},
        {"Menlo", 13.0, :medium},
        {"Helvetica Neue", 18.0, :semibold}
      ]

      queries =
        for i <- 1..100 do
          {family, size, weight} = Enum.at(font_specs, rem(i, 4))

          Query.new(
            text: "Vitro CoreText cached measurement row ##{i}",
            font_family: family,
            font_size: size,
            font_weight: weight
          )
        end

      # Warm font/paragraph caches once, then time 100-query batch
      warm = NIF.measure_batch(Enum.take(queries, 4))
      assert length(warm) == 4

      t0 = System.monotonic_time(:microsecond)
      results = NIF.measure_batch(queries)
      elapsed_ms = (System.monotonic_time(:microsecond) - t0) / 1_000.0

      assert length(results) == 100

      assert Enum.all?(results, fn
               %Result{width: w, height: h, line_count: lc} ->
                 w > 0.0 and h > 0.0 and lc >= 1

               _ ->
                 false
             end)

      assert elapsed_ms < 250.0

      host_path = MacOS.default_host_path()
      assert File.regular?(host_path)
      assert {"vitro_macos_host 1\n", 0} = System.cmd(host_path, ["--version"])
    end
  end
end
