defmodule Vitro.IOSSimulatorDriverTest do
  use ExUnit.Case, async: true

  alias Vitro.Driver.IOSSimulator
  alias Vitro.Protocol
  alias Vitro.Protocol.Event
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  describe "Vitro.Driver.IOSSimulator localhost TCP bridge" do
    test "buffers initial batch, replays on connect, streams live batches, decodes TCP events, and handles reconnect" do
      port = 47_900 + rem(System.unique_integer([:positive]), 900)
      {:ok, drv} = start_supervised({IOSSimulator, port: port})
      assert :ok = IOSSimulator.subscribe(drv, self())

      # CoreText measurement works via NIF when loaded on macOS
      if Vitro.Driver.MacOS.NIF.loaded?() do
        assert {:ok, [%Result{} = res]} =
                 IOSSimulator.measure_text(drv, [Query.new(text: "iOS TCP", font_size: 15.0)])

        assert res.width > 0.0
      end

      # 1. Apply batch BEFORE simulator client connects -> buffered for replay
      batch1 =
        Protocol.encode_batch!([
          {:create_node, 1, :window},
          {:update_props, 1, %{title: "Sim"}},
          {:commit_batch, 1}
        ])

      assert :ok = IOSSimulator.apply_batch(drv, batch1)

      # 2. Connect raw TCP client (packet: 4) -> immediately receives replayed batch1
      {:ok, sock1} =
        :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, {:packet, 4}, {:active, false}], 2_000)

      assert {:ok, ^batch1} = :gen_tcp.recv(sock1, 0, 2_000)

      # 3. Apply 2nd live batch -> streamed immediately
      batch2 = Protocol.encode_batch!([{:create_node, 2, :text}, {:commit_batch, 2}])
      assert :ok = IOSSimulator.apply_batch(drv, batch2)
      assert {:ok, ^batch2} = :gen_tcp.recv(sock1, 0, 2_000)

      # 4. Send encoded Event from TCP client back to Elixir IOSSimulator
      ev = %Event{
        type: :pointer_down,
        node_id: 2,
        data: %{x: 15.0, y: 25.0, button: 1, modifiers: 0}
      }

      assert :ok = :gen_tcp.send(sock1, Event.encode!(ev))
      assert_receive {:vitro_event, %Event{type: :pointer_down, node_id: 2} = received}, 2_000
      assert_in_delta received.data.x, 15.0, 1.0e-4
      assert_in_delta received.data.y, 25.0, 1.0e-4

      # 5. Close first client and reconnect a 2nd client -> replays both batches cleanly
      :ok = :gen_tcp.close(sock1)

      {:ok, sock2} =
        :gen_tcp.connect({127, 0, 0, 1}, port, [:binary, {:packet, 4}, {:active, false}], 2_000)

      assert {:ok, ^batch1} = :gen_tcp.recv(sock2, 0, 2_000)
      assert {:ok, ^batch2} = :gen_tcp.recv(sock2, 0, 2_000)
      :ok = :gen_tcp.close(sock2)
    end
  end

  describe "priv/vitro_macos_host native binary integration" do
    @tag :macos
    test "accepts headless non-visible window batch over Port {:packet, 4} and exits cleanly on EOF" do
      host_path = Path.join(:code.priv_dir(:vitro) |> to_string(), "vitro_macos_host")
      assert File.regular?(host_path)

      port =
        Port.open({:spawn_executable, String.to_charlist(host_path)}, [
          :binary,
          {:packet, 4},
          :exit_status
        ])

      batch =
        Protocol.encode_batch!([
          {:create_node, 1, :window},
          {:update_props, 1, %{title: "Headless Test", visible: false, width: 320, height: 240}},
          {:set_frame, 1, 0.0, 0.0, 320.0, 240.0},
          {:commit_batch, 1}
        ])

      ref = Port.monitor(port)
      assert true == Port.command(port, batch)
      # Closing the Port closes stdin (EOF), triggering clean termination on main thread
      Port.close(port)
      assert_receive {:DOWN, ^ref, :port, ^port, :normal}, 2_000

      receive do
        {^port, {:exit_status, status}} -> assert status == 0
      after
        50 -> :ok
      end
    end
  end
end
