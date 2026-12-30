defmodule Vitro.TelemetryAndDialogsTest do
  use ExUnit.Case, async: false

  alias Vitro.Desktop.Dialogs
  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Runtime
  alias Vitro.Telemetry

  defmodule TelemetryTestApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{n: 0}

    @impl true
    def render(state) do
      Node.window([title: "Telemetry App", width: 400, height: 300], [
        Node.text("N=#{state.n}", key: :txt)
      ])
    end

    @impl true
    def handle_info(:bump, state), do: %{state | n: state.n + 1}
    def handle_info(_msg, state), do: state
  end

  defmodule CrashyTelemetryComp do
    use Vitro.Component

    @impl true
    def init(props) do
      if pid = props[:notify_pid], do: send(pid, {:comp_ready, props[:id], self()})
      %{id: props[:id]}
    end

    @impl true
    def render(_state, props), do: Node.view([key: {:c, props[:id]}], [])
  end

  defmodule CompHostApp do
    use Vitro.App

    @impl true
    def init(opts), do: %{notify_pid: Keyword.fetch!(opts, :notify_pid)}

    @impl true
    def render(state) do
      Node.window([], [
        Node.component(CrashyTelemetryComp, :c1, %{id: :c1, notify_pid: state.notify_pid})
      ])
    end
  end

  describe "Vitro.Telemetry" do
    test "attaches, lists, executes, detaches, and isolates crashing handlers" do
      id1 = {:test_handler, System.unique_integer([:positive])}
      id2 = {:crash_handler, System.unique_integer([:positive])}
      ev = [:vitro, :test, :event]
      test_pid = self()

      on_exit(fn ->
        _ = Telemetry.detach(id1)
        _ = Telemetry.detach(id2)
      end)

      assert :ok =
               Telemetry.attach(
                 id1,
                 ev,
                 fn name, meas, meta, cfg ->
                   send(test_pid, {:telemetry_got, name, meas, meta, cfg})
                 end,
                 :my_cfg
               )

      assert {:error, :already_exists} = Telemetry.attach(id1, ev, fn _, _, _, _ -> :ok end)

      handlers = Telemetry.list_handlers(ev)
      assert Enum.any?(handlers, &(&1.id == id1))

      assert :ok = Telemetry.execute(ev, %{duration_us: 42}, %{source: :unit})
      assert_receive {:telemetry_got, ^ev, %{duration_us: 42}, %{source: :unit}, :my_cfg}

      # Crashing handler does not crash caller and is auto-detached
      assert :ok = Telemetry.attach(id2, ev, fn _, _, _, _ -> raise "boom" end)
      assert :ok = Telemetry.execute(ev, %{duration_us: 99}, %{})
      assert_receive {:telemetry_got, ^ev, %{duration_us: 99}, %{}, :my_cfg}
      refute Enum.any?(Telemetry.list_handlers(ev), &(&1.id == id2))
      assert {:error, :not_found} = Telemetry.detach(id2)

      assert :ok = Telemetry.detach(id1)
      assert {:error, :not_found} = Telemetry.detach(id1)
    end
  end

  describe "Vitro.Runtime telemetry instrumentation" do
    test "emits frame, component restart, and hot_reload telemetry events" do
      test_pid = self()
      hid = {:runtime_telemetry, System.unique_integer([:positive])}

      events = [
        [:vitro, :frame, :stop],
        [:vitro, :component, :restart],
        [:vitro, :hot_reload, :done]
      ]

      on_exit(fn -> _ = Telemetry.detach(hid) end)

      :ok =
        Telemetry.attach(hid, events, fn name, meas, meta, _cfg ->
          send(test_pid, {:rt_telemetry, name, meas, meta})
        end)

      {:ok, driver} = start_supervised(Memory)
      {:ok, rt} = start_supervised({Runtime, app: TelemetryTestApp, driver: driver})

      assert_receive {:rt_telemetry, [:vitro, :frame, :stop], meas, meta}
      assert is_integer(meas.total_us) and meas.total_us >= 0
      assert is_integer(meas.render_us) and meas.render_us >= 0
      assert is_integer(meas.reconcile_us) and meas.reconcile_us >= 0
      assert is_integer(meas.layout_us) and meas.layout_us >= 0
      assert is_integer(meas.encode_us) and meas.encode_us >= 0
      assert is_integer(meas.driver_us) and meas.driver_us >= 0
      assert meta.app == TelemetryTestApp

      # Hot reload event
      send(rt, {:vitro_hot_reload, [TelemetryTestApp]})
      assert_receive {:rt_telemetry, [:vitro, :hot_reload, :done], _meas, _meta}, 1_000
      assert_receive {:rt_telemetry, [:vitro, :frame, :stop], _meas, _meta}, 1_000

      # Component restart telemetry
      {:ok, drv2} = start_supervised(Memory, id: :drv2)

      {:ok, _rt2} =
        start_supervised(
          {Runtime, app: CompHostApp, app_opts: [notify_pid: self()], driver: drv2},
          id: :rt2
        )

      assert_receive {:comp_ready, :c1, comp_pid1}, 1_000
      Process.exit(comp_pid1, :kill)
      assert_receive {:comp_ready, :c1, _comp_pid2}, 1_000

      assert_receive {:rt_telemetry, [:vitro, :component, :restart], %{count: 1},
                      %{component_id: :c1}},
                     1_000
    end
  end

  describe "Vitro.Desktop.Dialogs.Memory" do
    test "returns configured open_file, save_file, and alert outcomes" do
      {:ok, dlg} =
        start_supervised({
          Dialogs.Memory,
          open_file: {:ok, "/tmp/demo.txt"},
          save_file: {:ok, "/tmp/out.txt"},
          alert: {:ok, :confirm}
        })

      assert {:ok, "/tmp/demo.txt"} = Dialogs.Memory.open_file(dlg, title: "Open")
      assert {:ok, "/tmp/out.txt"} = Dialogs.Memory.save_file(dlg, title: "Save")
      assert {:ok, :confirm} = Dialogs.Memory.alert(dlg, "Delete?", message: "Sure?")
    end
  end
end
