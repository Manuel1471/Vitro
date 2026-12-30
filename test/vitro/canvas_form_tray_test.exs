defmodule Vitro.CanvasFormTrayTest do
  use ExUnit.Case, async: true

  alias Vitro.Canvas
  alias Vitro.Driver.Memory
  alias Vitro.Form
  alias Vitro.Node
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.Tray
  alias Vitro.WindowManager

  defmodule MultiWinApp do
    use Vitro.App

    @impl true
    def init(opts), do: %{name: Keyword.fetch!(opts, :name), ticks: 0}

    @impl true
    def render(state) do
      Node.window([title: state.name, width: 400, height: 300], [
        Node.text("#{state.name}: #{state.ticks}", key: :txt)
      ])
    end

    @impl true
    def handle_info(:broadcast_tick, state), do: %{state | ticks: state.ticks + 1}
    def handle_info(_msg, state), do: state
  end

  defmodule TabFocusApp do
    use Vitro.App

    @impl true
    def init(_opts), do: %{}

    @impl true
    def render(_state) do
      Node.window([title: "Tab Focus"], [
        Node.text_input(key: :in1, value: "one", placeholder: "One"),
        Node.text_input(key: :in2, value: "disabled", disabled: true, placeholder: "Two"),
        Node.text_input(key: :in3, value: "three", placeholder: "Three")
      ])
    end
  end

  describe "Vitro.Canvas 2D binary command builder" do
    test "encodes all 6 opcodes in Big-Endian binary and formats gradient strings" do
      rgba = {:rgba, 10, 20, 30, 255}

      bin =
        Canvas.new()
        |> Canvas.clear(rgba)
        |> Canvas.fill_rect(1, 2, 30, 40, rgba)
        |> Canvas.fill_rounded_rect(5, 6, 70, 80, 12, rgba)
        |> Canvas.stroke_rect(9, 10, 50, 60, 2.5, rgba)
        |> Canvas.fill_circle(100, 120, 25, rgba)
        |> Canvas.stroke_line(0, 0, 100, 100, 1.5, rgba)
        |> Canvas.to_binary()

      expected =
        <<0x06, 10, 20, 30, 255>> <>
          <<0x01, 1.0::float-32, 2.0::float-32, 30.0::float-32, 40.0::float-32, 10, 20, 30, 255>> <>
          <<0x02, 5.0::float-32, 6.0::float-32, 70.0::float-32, 80.0::float-32, 12.0::float-32,
            10, 20, 30,
            255>> <>
          <<0x03, 9.0::float-32, 10.0::float-32, 50.0::float-32, 60.0::float-32, 2.5::float-32,
            10, 20, 30,
            255>> <>
          <<0x04, 100.0::float-32, 120.0::float-32, 25.0::float-32, 10, 20, 30, 255>> <>
          <<0x05, 0.0::float-32, 0.0::float-32, 100.0::float-32, 100.0::float-32, 1.5::float-32,
            10, 20, 30, 255>>

      assert bin == expected

      grad = Canvas.gradient(90, [{:rgba, 56, 189, 248, 255}, {:rgba, 99, 102, 241, 255}])
      assert grad =~ ~r/^linear:90(\.0)?:#38BDF8FF,#6366F1FF$/i
    end
  end

  describe "Vitro.Form" do
    test "validates required, min_length, max_length, format, and custom rules" do
      rules = %{
        email: [:required, {:format, ~r/@/}],
        password: [:required, {:min_length, 8}],
        username: [
          {:max_length, 10},
          {:custom, fn v -> if v == "root", do: {:error, "reserved"}, else: :ok end}
        ]
      }

      form = Form.new(%{email: "", password: "short", username: "root"}, rules)
      refute form.dirty?

      form =
        form
        |> Form.touch(:email)
        |> Form.validate()

      refute Form.valid?(form)
      assert Form.field_error(form, :email) != nil
      assert Form.field_error(form, :password) != nil
      assert Form.field_error(form, :username) == "reserved"
      assert map_size(Form.errors(form)) == 3

      form2 =
        form
        |> Form.set_field(:email, "ada@vitro.dev")
        |> Form.set_field(:password, "supersecret")
        |> Form.set_field(:username, "ada")
        |> Form.validate()

      assert form2.dirty?
      assert Form.valid?(form2)
      assert Form.errors(form2) == %{}

      assert Form.values(form2) == %{
               email: "ada@vitro.dev",
               password: "supersecret",
               username: "ada"
             }

      form_long = form2 |> Form.set_field(:username, "waytoolongname") |> Form.validate()
      refute Form.valid?(form_long)
      assert Form.field_error(form_long, :username) != nil
    end
  end

  describe "Vitro.Tray.Memory" do
    test "updates title/symbol/menu and notifies subscribers on simulated click" do
      spec =
        Tray.tray_item(title: "Vitro", symbol: "sparkles", tooltip: "Vitro App", on_click: :open)

      assert is_map(spec)

      {:ok, tray} = start_supervised({Tray.Memory, title: "Init"})
      assert :ok = Tray.Memory.subscribe(tray, self())
      assert :ok = Tray.Memory.set_title(tray, "Running")
      assert :ok = Tray.Memory.set_symbol(tray, "bolt.fill")
      assert :ok = Tray.Memory.set_menu(tray, [%{label: "Quit", action: :quit}])

      st = Tray.Memory.get_state(tray)
      assert st.title == "Running"
      assert st.symbol == "bolt.fill"
      assert length(st.menu) == 1

      assert :ok = Tray.Memory.simulate_click(tray)
      assert_receive {:tray_click, _}
    end
  end

  describe "Vitro.WindowManager" do
    test "opens 3 windows, broadcasts, closes, and auto-cleans on :DOWN" do
      {:ok, wm} = start_supervised(WindowManager)
      {:ok, d1} = start_supervised(Memory, id: :wm_d1)
      {:ok, d2} = start_supervised(Memory, id: :wm_d2)
      {:ok, d3} = start_supervised(Memory, id: :wm_d3)

      assert {:ok, p1} =
               WindowManager.open_window(wm, :w1,
                 app: MultiWinApp,
                 app_opts: [name: "W1"],
                 driver: d1
               )

      assert {:ok, p2} =
               WindowManager.open_window(wm, :w2,
                 app: MultiWinApp,
                 app_opts: [name: "W2"],
                 driver: d2
               )

      assert {:ok, p3} =
               WindowManager.open_window(wm, :w3,
                 app: MultiWinApp,
                 app_opts: [name: "W3"],
                 driver: d3
               )

      assert MapSet.new(WindowManager.list_windows(wm)) == MapSet.new([:w1, :w2, :w3])
      assert {:ok, ^p1} = WindowManager.get_window(wm, :w1)

      assert :ok = WindowManager.broadcast(wm, :broadcast_tick)
      assert Runtime.app_state(p1).ticks == 1
      assert Runtime.app_state(p2).ticks == 1
      assert Runtime.app_state(p3).ticks == 1

      assert :ok = WindowManager.close_window(wm, :w2)
      assert :error = WindowManager.get_window(wm, :w2)
      assert {:error, :not_found} = WindowManager.close_window(wm, :w2)

      # Kill w3 runtime process -> WindowManager cleans up via :DOWN
      ref3 = Process.monitor(p3)
      Process.exit(p3, :kill)
      assert_receive {:DOWN, ^ref3, :process, ^p3, _}, 1_000
      # Sync mailbox
      assert WindowManager.list_windows(wm) == [:w1]
    end
  end

  describe "Vitro.Runtime Tab and Shift+Tab focus cycling" do
    test "cycles forward and backward across enabled :text_input nodes, skipping disabled" do
      {:ok, driver} = start_supervised(Memory)
      {:ok, rt} = start_supervised({Runtime, app: TabFocusApp, driver: driver})

      inputs =
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.filter(fn {_id, n} -> n.primitive == :text_input end)
        |> Enum.sort_by(fn {id, _n} -> id end)

      [{id1, _}, {_id2_disabled, _}, {id3, _}] = inputs
      assert Runtime.focused_node(rt) == nil

      # Tab (key_code 48) -> id1
      :ok =
        Memory.simulate_event(driver, %Event{
          type: :key_down,
          node_id: 0,
          data: %{key_code: 48, modifiers: 0, text: ""}
        })

      assert Runtime.focused_node(rt) == id1

      # Tab -> skips disabled id2 -> id3
      :ok =
        Memory.simulate_event(driver, %Event{
          type: :key_down,
          node_id: 0,
          data: %{key_code: 48, modifiers: 0, text: ""}
        })

      assert Runtime.focused_node(rt) == id3

      # Tab (key_code 9 also works) -> wraps to id1
      :ok =
        Memory.simulate_event(driver, %Event{
          type: :key_down,
          node_id: 0,
          data: %{key_code: 9, modifiers: 0, text: ""}
        })

      assert Runtime.focused_node(rt) == id1

      # Shift+Tab (modifiers: 1) -> wraps backward to id3
      :ok =
        Memory.simulate_event(driver, %Event{
          type: :key_down,
          node_id: 0,
          data: %{key_code: 48, modifiers: 1, text: ""}
        })

      assert Runtime.focused_node(rt) == id3
    end
  end
end
