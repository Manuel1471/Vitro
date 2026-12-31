defmodule Vitro.ChannelAndPluginsTest do
  use ExUnit.Case, async: true

  alias Vitro.Channel
  alias Vitro.Channel.Codec
  alias Vitro.Channel.Transport
  alias Vitro.Plugins.{Biometrics, DeviceInfo, Haptics, SecureStorage, Share}

  defmodule CustomEchoPlugin do
    use Vitro.Plugin, name: "custom_echo", capabilities: [:echo, :events]

    def echo(channel, msg, opts \\ []) do
      invoke(channel, "echo", %{"msg" => msg}, opts)
    end
  end

  defp start_channel_with_memory(handlers \\ %{}, transport_opts \\ []) do
    transport = start_supervised!({Transport.Memory, [handlers: handlers] ++ transport_opts})
    channel = start_supervised!({Channel, transport: transport})
    {channel, transport}
  end

  describe "Vitro.Channel.Codec" do
    test "round-trips all supported primitive and nested types" do
      values = [
        nil,
        true,
        false,
        0,
        1,
        -1,
        42,
        -987_654_321_012,
        -0x8000000000000000,
        0x7FFFFFFFFFFFFFFF,
        0.0,
        3.141592653589793,
        -1.25e-10,
        "",
        "hello vitro",
        "こんにちは 🚀 café",
        {:bytes, <<>>},
        {:bytes, <<0, 1, 2, 128, 255, 254>>},
        [],
        [nil, true, false, -7, 2.5, "abc", {:bytes, <<1, 2, 3>>}],
        %{},
        %{
          "nil" => nil,
          "bools" => [true, false],
          "nums" => [-42, 0, 9001, 1.5],
          "text" => "utf8-✓",
          "raw" => {:bytes, <<0xDE, 0xAD, 0xBE, 0xEF>>},
          "nested" => %{
            "items" => [
              %{"id" => 1, "tags" => ["a", "b"]},
              %{"id" => 2, "blob" => {:bytes, <<9, 8, 7>>}}
            ]
          }
        }
      ]

      for value <- values do
        assert {:ok, encoded} = Codec.encode(value)
        assert <<"VTC", 1::8, _rest::binary>> = encoded
        assert {:ok, decoded} = Codec.decode(encoded)
        assert decoded == value
        assert Codec.decode!(Codec.encode!(value)) == value
      end
    end

    test "rejects malformed binaries cleanly with {:error, _}" do
      {:ok, valid_nil} = Codec.encode(nil)

      malformed_inputs = [
        :not_a_binary,
        123,
        <<>>,
        <<"VT">>,
        <<"VTC">>,
        <<"VTC", 1>>,
        <<"BAD", 1, 0>>,
        <<"VTC", 2, 0>>,
        <<"VTC", 1, 0xFF>>,
        # invalid boolean byte
        <<"VTC", 1, 0x01, 2>>,
        # truncated int64
        <<"VTC", 1, 0x02, 0, 0, 0>>,
        # truncated float64
        <<"VTC", 1, 0x03, 0, 0, 0, 0>>,
        # non-finite IEEE 754 float (NaN)
        <<"VTC", 1, 0x03, 0x7F, 0xF8, 0, 0, 0, 0, 0, 0>>,
        # truncated string
        <<"VTC", 1, 0x04, 0, 0, 0, 10, "abc">>,
        # invalid UTF-8 string
        <<"VTC", 1, 0x04, 0, 0, 0, 2, 0xFF, 0xFE>>,
        # truncated bytes
        <<"VTC", 1, 0x05, 0, 0, 0, 4, 1, 2>>,
        # list claiming more elements than bytes available
        <<"VTC", 1, 0x06, 0, 0, 0, 5, 0>>,
        # map claiming duplicate keys
        <<"VTC", 1, 0x07, 0, 0, 0, 2, 0, 0, 0, 1, "k", 0x00, 0, 0, 0, 1, "k", 0x00>>,
        # trailing bytes after valid frame
        valid_nil <> <<0x00>>
      ]

      for input <- malformed_inputs do
        assert {:error, _reason} = Codec.decode(input)
      end

      assert_raise ArgumentError, fn ->
        Codec.decode!(<<"BAD", 1, 0>>)
      end
    end

    test "rejects unsupported or out-of-bounds Elixir values during encode" do
      assert {:error, {:unsupported_value, :atom}} = Codec.encode(:atom)
      assert {:error, {:invalid_map_key, :atom_key}} = Codec.encode(%{atom_key: 1})
      assert {:error, {:integer_out_of_range, _}} = Codec.encode(0x8000000000000000)
      assert {:error, :invalid_utf8} = Codec.encode(<<0xFF, 0xFE>>)
      assert {:error, {:improper_list, :tail}} = Codec.encode([1 | :tail])

      deep = Enum.reduce(1..70, 1, fn _, acc -> [acc] end)
      assert {:error, :max_depth_exceeded} = Codec.encode(deep)

      assert_raise ArgumentError, fn ->
        Codec.encode!(:unsupported)
      end
    end
  end

  describe "Vitro.Channel + Vitro.Channel.Transport.Memory" do
    test "correlates concurrent async requests and responses accurately" do
      {channel, transport} =
        start_channel_with_memory(%{
          "worker" => fn
            "compute", %{"id" => id, "delay" => delay} ->
              Process.sleep(delay)
              {:ok, %{"id" => id, "doubled" => id * 2}}
          end
        })

      tasks = [
        Task.async(fn ->
          {1, Channel.invoke(channel, "worker", "compute", %{"id" => 1, "delay" => 40})}
        end),
        Task.async(fn ->
          {2, Channel.invoke(channel, "worker", "compute", %{"id" => 2, "delay" => 5})}
        end),
        Task.async(fn ->
          {3, Channel.invoke(channel, "worker", "compute", %{"id" => 3, "delay" => 20})}
        end)
      ]

      results = Task.await_many(tasks, 2_000)

      assert results == [
               {1, {:ok, %{"id" => 1, "doubled" => 2}}},
               {2, {:ok, %{"id" => 2, "doubled" => 4}}},
               {3, {:ok, %{"id" => 3, "doubled" => 6}}}
             ]

      calls = Transport.Memory.recorded_calls(transport)
      assert length(calls) == 3
      assert Enum.map(calls, & &1.plugin) == ["worker", "worker", "worker"]
      assert Enum.all?(calls, fn c -> c.method == "compute" and is_binary(c.payload_bin) end)

      :ok = Transport.Memory.clear_calls(transport)
      assert Transport.Memory.recorded_calls(transport) == []
    end

    test "returns {:error, :timeout} when call exceeds custom timeout" do
      {channel, _transport} =
        start_channel_with_memory(
          %{
            "slow" => fn "hang", _args ->
              Process.sleep(150)
              {:ok, %{"done" => true}}
            end
          },
          unhandled: :drop
        )

      assert {:error, :timeout} =
               Channel.invoke(channel, "slow", "hang", %{}, timeout: 25)

      assert {:error, :timeout} =
               Channel.invoke(channel, "missing_dropped", "ping", %{}, timeout: 20)
    end

    test "supports in-Elixir register_handler/3 overriding transport and unregister_handler/2" do
      {channel, transport} =
        start_channel_with_memory(%{
          "alpha" => fn "ping", _args -> {:ok, %{"source" => "transport"}} end
        })

      assert {:ok, %{"source" => "transport"}} = Channel.invoke(channel, "alpha", "ping")

      :ok =
        Channel.register_handler(channel, "alpha", fn
          "ping", %{"n" => n} -> {:ok, %{"source" => "elixir", "n" => n}}
          "ok_only", _args -> :ok
          "fail", _args -> {:error, :boom}
        end)

      assert {:ok, %{"source" => "elixir", "n" => 7}} =
               Channel.invoke(channel, "alpha", "ping", %{"n" => 7})

      assert {:ok, nil} = Channel.invoke(channel, "alpha", "ok_only")
      assert {:error, :boom} = Channel.invoke(channel, "alpha", "fail")

      # In-Elixir handler intercepted without sending over transport
      assert length(Transport.Memory.recorded_calls(transport)) == 1

      :ok = Channel.unregister_handler(channel, "alpha")
      assert {:ok, %{"source" => "transport"}} = Channel.invoke(channel, "alpha", "ping")
      assert length(Transport.Memory.recorded_calls(transport)) == 2
    end

    test "delivers native event streams and cleans up subscribers on :DOWN" do
      {channel, transport} = start_channel_with_memory()

      :ok = Channel.subscribe(channel, "location", "update")
      assert Channel.subscribers(channel, "location", "update") == [self()]

      :ok = Transport.Memory.emit_event(transport, "location", "update", %{"lat" => 37.77})
      assert_receive {:vitro_channel_event, "location", "update", %{"lat" => 37.77}}

      # Also verify binary-encoded native event frames sent directly to channel
      {:ok, encoded_event} = Codec.encode(%{"lat" => 40.71})
      send(channel, {:vitro_channel_event_bin, "location", "update", encoded_event})
      assert_receive {:vitro_channel_event, "location", "update", %{"lat" => 40.71}}

      # Spawn a separate subscriber and verify automatic cleanup when it exits
      test_pid = self()

      sub_pid =
        spawn(fn ->
          receive do
            :stop -> :ok
          end
        end)

      sub_ref = Process.monitor(sub_pid)
      :ok = Channel.subscribe(channel, "location", "update", sub_pid)

      subs_before = Channel.subscribers(channel, "location", "update")
      assert MapSet.new(subs_before) == MapSet.new([test_pid, sub_pid])

      send(sub_pid, :stop)
      assert_receive {:DOWN, ^sub_ref, :process, ^sub_pid, :normal}

      # Allow GenServer to process its own :DOWN message before querying subscribers
      _ = :sys.get_state(channel)

      assert Channel.subscribers(channel, "location", "update") == [test_pid]

      :ok = Channel.unsubscribe(channel, "location", "update")
      assert Channel.subscribers(channel, "location", "update") == []
    end

    test "supports custom plugins built with use Vitro.Plugin" do
      {channel, _transport} =
        start_channel_with_memory(%{
          "custom_echo" => fn "echo", %{"msg" => msg} -> {:ok, %{"echo" => msg}} end
        })

      assert CustomEchoPlugin.plugin_name() == "custom_echo"
      assert CustomEchoPlugin.capabilities() == [:echo, :events]
      assert {:ok, %{"echo" => "hi"}} = CustomEchoPlugin.echo(channel, "hi")

      :ok = CustomEchoPlugin.subscribe(channel, "ping")
      :ok = Channel.emit_event(channel, "custom_echo", "ping", %{"seq" => 1})
      assert_receive {:vitro_channel_event, "custom_echo", "ping", %{"seq" => 1}}
    end
  end

  describe "Official plugins via Vitro.Channel + Transport.Memory" do
    test "Vitro.Plugins.Haptics triggers impact, notification, and selection" do
      {channel, transport} = start_channel_with_memory(%{"haptics" => Haptics.memory_handler()})

      assert Haptics.plugin_name() == "haptics"
      assert Haptics.capabilities() == [:impact, :notification, :selection]

      assert :ok = Haptics.impact(channel, :light)
      assert :ok = Haptics.impact(channel, :medium)
      assert :ok = Haptics.impact(channel, :heavy)
      assert {:error, {:invalid_style, :extreme}} = Haptics.impact(channel, :extreme)

      assert :ok = Haptics.notification(channel, :success)
      assert :ok = Haptics.notification(channel, :warning)
      assert :ok = Haptics.notification(channel, :error)

      assert {:error, {:invalid_notification_type, :unknown}} =
               Haptics.notification(channel, :unknown)

      assert :ok = Haptics.selection(channel)

      calls = Transport.Memory.recorded_calls(transport)

      assert Enum.map(calls, &{&1.plugin, &1.method, &1.args}) == [
               {"haptics", "impact", %{"style" => "light"}},
               {"haptics", "impact", %{"style" => "medium"}},
               {"haptics", "impact", %{"style" => "heavy"}},
               {"haptics", "notification", %{"type" => "success"}},
               {"haptics", "notification", %{"type" => "warning"}},
               {"haptics", "notification", %{"type" => "error"}},
               {"haptics", "selection", %{}}
             ]
    end

    test "Vitro.Plugins.SecureStorage put/get/has_key?/delete lifecycle" do
      {channel, _transport} =
        start_channel_with_memory(%{"secure_storage" => SecureStorage.memory_handler()})

      assert SecureStorage.plugin_name() == "secure_storage"
      assert SecureStorage.capabilities() == [:put, :get, :delete, :has_key]

      assert {:ok, false} = SecureStorage.has_key?(channel, "api_token")
      assert {:error, :not_found} = SecureStorage.get(channel, "api_token")

      assert :ok = SecureStorage.put(channel, "api_token", "secret-123")
      assert {:ok, true} = SecureStorage.has_key?(channel, "api_token")
      assert {:ok, "secret-123"} = SecureStorage.get(channel, "api_token")

      # Raw binary value support via {:bytes, binary}
      assert :ok = SecureStorage.put(channel, "key_blob", {:bytes, <<1, 2, 3, 255>>})
      assert {:ok, {:bytes, <<1, 2, 3, 255>>}} = SecureStorage.get(channel, "key_blob")

      assert :ok = SecureStorage.delete(channel, "api_token")
      assert {:ok, false} = SecureStorage.has_key?(channel, "api_token")
      assert {:error, :not_found} = SecureStorage.get(channel, "api_token")

      assert {:error, {:invalid_key, ""}} = SecureStorage.put(channel, "", "x")
      assert {:error, {:invalid_value, 123}} = SecureStorage.put(channel, "k", 123)
    end

    test "Vitro.Plugins.Biometrics supports availability, success, and failures" do
      {channel_ok, transport_ok} =
        start_channel_with_memory(%{
          "biometrics" => Biometrics.memory_handler(available: true, outcome: :authenticated)
        })

      assert Biometrics.plugin_name() == "biometrics"
      assert Biometrics.capabilities() == [:available, :authenticate]

      assert {:ok, true} = Biometrics.available?(channel_ok)

      assert {:ok, :authenticated} =
               Biometrics.authenticate(channel_ok, "Unlock vault", fallback_title: "Use Passcode")

      assert {:ok, :authenticated} =
               Biometrics.authenticate(channel_ok, %{reason: "Confirm transfer"})

      [_, call1, call2] = Transport.Memory.recorded_calls(transport_ok)
      assert call1.args == %{"reason" => "Unlock vault", "fallback_title" => "Use Passcode"}
      assert call2.args == %{"reason" => "Confirm transfer"}

      for outcome <- [:cancelled, :unavailable, :failed] do
        transport =
          start_supervised!(
            {Transport.Memory,
             handlers: %{"biometrics" => Biometrics.memory_handler(outcome: outcome)}},
            id: {:bio_transport, outcome}
          )

        channel =
          start_supervised!({Channel, transport: transport}, id: {:bio_channel, outcome})

        assert {:error, ^outcome} = Biometrics.authenticate(channel, "Confirm")
      end

      transport_unavail =
        start_supervised!(
          {Transport.Memory,
           handlers: %{"biometrics" => Biometrics.memory_handler(available: false)}},
          id: :bio_transport_unavail
        )

      channel_unavail =
        start_supervised!({Channel, transport: transport_unavail}, id: :bio_channel_unavail)

      assert {:ok, false} = Biometrics.available?(channel_unavail)
      assert {:error, :unavailable} = Biometrics.authenticate(channel_unavail, "Unlock")
      assert {:error, {:invalid_reason, ""}} = Biometrics.authenticate(channel_unavail, "")
    end

    test "Vitro.Plugins.Share shares text and files with optional metadata" do
      {channel, transport} = start_channel_with_memory(%{"share" => Share.memory_handler()})

      assert Share.plugin_name() == "share"
      assert Share.capabilities() == [:share_text, :share_file]

      assert :ok =
               Share.share_text(channel, "Check out Vitro!",
                 title: "Share Vitro",
                 subject: "Vitro Framework"
               )

      assert :ok =
               Share.share_file(channel, "/tmp/report.pdf",
                 mime_type: "application/pdf",
                 title: "Quarterly Report"
               )

      assert {:error, {:invalid_text, ""}} = Share.share_text(channel, "")
      assert {:error, {:invalid_path, ""}} = Share.share_file(channel, "")

      calls = Transport.Memory.recorded_calls(transport)

      assert Enum.map(calls, &{&1.plugin, &1.method, &1.args}) == [
               {"share", "share_text",
                %{
                  "text" => "Check out Vitro!",
                  "title" => "Share Vitro",
                  "subject" => "Vitro Framework"
                }},
               {"share", "share_file",
                %{
                  "path" => "/tmp/report.pdf",
                  "mime_type" => "application/pdf",
                  "title" => "Quarterly Report"
                }}
             ]
    end

    test "Vitro.Plugins.DeviceInfo returns normalized device info map" do
      {channel, _transport} =
        start_channel_with_memory(%{
          "device_info" =>
            DeviceInfo.memory_handler(
              os: "iOS 18.2",
              platform: "mobile",
              arch: "arm64",
              locale: "es_ES",
              dark_mode: true
            )
        })

      assert DeviceInfo.plugin_name() == "device_info"
      assert DeviceInfo.capabilities() == [:info]

      assert {:ok,
              %{
                os: "iOS 18.2",
                platform: "mobile",
                arch: "arm64",
                locale: "es_ES",
                dark_mode: true
              }} = DeviceInfo.info(channel)
    end
  end
end
