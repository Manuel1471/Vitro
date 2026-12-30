defmodule Vitro.HotReloadTest do
  use ExUnit.Case, async: false

  alias Vitro.Driver.Memory
  alias Vitro.HotReload
  alias Vitro.Protocol.Event
  alias Vitro.Runtime

  defp write_app_file(path, mod_name, label_prefix, mtime) do
    source = """
    defmodule #{mod_name} do
      use Vitro.App

      @impl true
      def init(_opts), do: %{count: 0}

      @impl true
      def render(state) do
        Vitro.Node.window([title: "HotReload", width: 400, height: 300], [
          Vitro.Node.text("#{label_prefix}: \#{state.count}", key: :label, on_click: :inc)
        ])
      end

      @impl true
      def handle_event(:inc, _ev, state) do
        %{state | count: state.count + 1}
      end
    end
    """

    File.write!(path, source)
    File.touch!(path, mtime)
  end

  defp find_text_content(driver) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {_id, node} ->
      if node.primitive == :text, do: {node.id, node.props[:content]}
    end)
  end

  test "recompiles modified app file, notifies runtime, and preserves app state" do
    uniq = System.unique_integer([:positive])
    tmp_dir = Path.join(System.tmp_dir!(), "vitro_hot_reload_test_#{uniq}")
    File.mkdir_p!(tmp_dir)
    app_file = Path.join(tmp_dir, "live_counter_app.ex")
    mod_name = "Vitro.HotReloadFixture#{uniq}"
    mod_atom = Module.concat([mod_name])

    on_exit(fn ->
      :code.purge(mod_atom)
      :code.delete(mod_atom)
      File.rm_rf!(tmp_dir)
    end)

    t1 = {{2026, 12, 30}, {12, 0, 0}}
    write_app_file(app_file, mod_name, "v1", t1)
    [{^mod_atom, _}] = Code.compile_file(app_file)

    {:ok, driver} = start_supervised(Memory)
    {:ok, runtime} = start_supervised({Runtime, app: mod_atom, driver: driver})

    test_pid = self()

    {:ok, reloader} =
      start_supervised({
        HotReload,
        paths: [tmp_dir],
        runtime: runtime,
        poll_interval_ms: 60_000,
        on_reload: fn mods -> send(test_pid, {:reloaded, mods}) end
      })

    {label_id, "v1: 0"} = find_text_content(driver)

    # Mutate app state to count: 5
    for _ <- 1..5 do
      :ok =
        Memory.simulate_event(driver, %Event{
          type: :pointer_down,
          node_id: label_id,
          data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
        })
    end

    assert Runtime.app_state(runtime) == %{count: 5}
    assert {^label_id, "v1: 5"} = find_text_content(driver)
    renders_before = Runtime.render_count(runtime)

    # Modify template on disk with strictly newer mtime and trigger check_now/1
    t2 = {{2026, 12, 30}, {12, 0, 5}}
    write_app_file(app_file, mod_name, "v2", t2)

    assert :ok = HotReload.check_now(reloader)
    assert_receive {:reloaded, reloaded_mods}, 2_000
    assert mod_atom in reloaded_mods

    # Wait for runtime to finish handling {:vitro_hot_reload, _} via synchronous call
    assert Runtime.render_count(runtime) > renders_before
    assert Runtime.app_state(runtime) == %{count: 5}
    assert {_id, "v2: 5"} = find_text_content(driver)
  end
end
