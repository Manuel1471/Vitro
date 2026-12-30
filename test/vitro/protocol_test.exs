defmodule Vitro.ProtocolTest do
  use ExUnit.Case, async: true

  alias Vitro.Primitive
  alias Vitro.Protocol
  alias Vitro.Protocol.Event

  describe "batch framing and mutation opcodes round-trip" do
    test "empty batch encodes with header and decodes to []" do
      assert {:ok, iodata} = Protocol.encode_batch([])
      bin = IO.iodata_to_binary(iodata)
      assert bin == <<"VTR", 1::8, 0::big-unsigned-32>>
      assert Protocol.encode_batch!([]) == bin
      assert {:ok, []} = Protocol.decode_batch(bin)
    end

    test "round-trips all 7 mutation opcodes in one batch" do
      ops = [
        {:create_node, 1, :window},
        {:create_node, 2, :view},
        {:create_node, 3, :text},
        {:create_node, 4, :text_input},
        {:create_node, 5, :image},
        {:create_node, 6, :scroll_view},
        {:create_node, 7, :canvas},
        {:update_props, 1, %{title: "Hello Vitro", resizable: true, width: 1024}},
        {:set_frame, 2, 10.5, 20.25, 300, 400},
        {:insert_child, 1, 2, 0},
        {:remove_node, 1, 2},
        {:destroy_node, 7},
        {:commit_batch, 42}
      ]

      assert {:ok, iodata} = Protocol.encode_batch(ops)
      assert is_list(iodata) or is_binary(iodata)
      bin = IO.iodata_to_binary(iodata)
      assert Protocol.encode_batch!(ops) == bin

      assert <<"VTR", 1::8, op_count::big-unsigned-32, _rest::binary>> = bin
      assert op_count == length(ops)

      assert {:ok, decoded} = Protocol.decode_batch(bin)
      assert length(decoded) == length(ops)

      assert Enum.at(decoded, 0) == {:create_node, 1, :window}
      assert Enum.at(decoded, 6) == {:create_node, 7, :canvas}

      assert {:update_props, 1, props} = Enum.at(decoded, 7)
      assert props[:title] == "Hello Vitro"
      assert props[:resizable] == true
      assert props[:width] == 1024

      assert {:set_frame, 2, x, y, w, h} = Enum.at(decoded, 8)
      assert_in_delta x, 10.5, 1.0e-5
      assert_in_delta y, 20.25, 1.0e-5
      assert_in_delta w, 300.0, 1.0e-5
      assert_in_delta h, 400.0, 1.0e-5

      assert Enum.at(decoded, 9) == {:insert_child, 1, 2, 0}
      assert Enum.at(decoded, 10) == {:remove_node, 1, 2}
      assert Enum.at(decoded, 11) == {:destroy_node, 7}
      assert Enum.at(decoded, 12) == {:commit_batch, 42}
    end

    test "round-trips all 7 primitives via create_node" do
      for prim <- Primitive.all(), {idx, id} <- [{0, 1}, {1, 0xFFFFFFFF}] do
        _ = idx
        ops = [{:create_node, id, prim}]
        bin = Protocol.encode_batch!(ops)
        assert {:ok, ^ops} = Protocol.decode_batch(bin)
      end
    end

    test "supports keyword list and empty props in update_props" do
      ops = [
        {:update_props, 10, [visible: false, z_index: 5, opacity: 0.75]},
        {:update_props, 11, %{}},
        {:update_props, 12, []}
      ]

      bin = Protocol.encode_batch!(ops)
      assert {:ok, decoded} = Protocol.decode_batch(bin)

      assert {:update_props, 10, %{visible: false, z_index: 5, opacity: 0.75}} =
               Enum.at(decoded, 0)

      assert {:update_props, 11, %{}} = Enum.at(decoded, 1)
      assert {:update_props, 12, %{}} = Enum.at(decoded, 2)
    end
  end

  describe "all 7 property value types" do
    test "round-trips nil, booleans, int64 extremes, float64, binaries/UTF-8, existing atoms, and RGBA" do
      # Ensure these atoms exist prior to decoding
      _existing = [:normal, :bold, :center, :contain, :vertical]

      props = %{
        nil_val: nil,
        bool_true: true,
        bool_false: false,
        int_zero: 0,
        int_neg: -42,
        int_max: 9_223_372_036_854_775_807,
        int_min: -9_223_372_036_854_775_808,
        float_zero: 0.0,
        float_pi: 3.141592653589793,
        float_neg: -1.0e100,
        float_tiny: 1.0e-100,
        str_empty: "",
        str_utf8: "こんにちは 🚀 Vitro αβγ",
        raw_bin: <<0, 1, 2, 254, 255>>,
        atom_val: :center,
        atom_weight: :bold,
        rgba_zero: {:rgba, 0, 0, 0, 0},
        rgba_max: {:rgba, 255, 255, 255, 255},
        rgba_mid: {:rgba, 12, 34, 56, 200}
      }

      bin = Protocol.encode_batch!([{:update_props, 1, props}])
      assert {:ok, [{:update_props, 1, decoded}]} = Protocol.decode_batch(bin)

      assert Map.fetch!(decoded, :nil_val) == nil
      assert Map.fetch!(decoded, :bool_true) == true
      assert Map.fetch!(decoded, :bool_false) == false
      assert Map.fetch!(decoded, :int_zero) == 0
      assert Map.fetch!(decoded, :int_neg) == -42
      assert Map.fetch!(decoded, :int_max) == 9_223_372_036_854_775_807
      assert Map.fetch!(decoded, :int_min) == -9_223_372_036_854_775_808
      assert Map.fetch!(decoded, :float_zero) === 0.0
      assert Map.fetch!(decoded, :float_pi) == 3.141592653589793
      assert Map.fetch!(decoded, :float_neg) == -1.0e100
      assert Map.fetch!(decoded, :float_tiny) == 1.0e-100
      assert Map.fetch!(decoded, :str_empty) == ""
      assert Map.fetch!(decoded, :str_utf8) == "こんにちは 🚀 Vitro αβγ"
      assert Map.fetch!(decoded, :raw_bin) == <<0, 1, 2, 254, 255>>
      assert Map.fetch!(decoded, :atom_val) == :center
      assert Map.fetch!(decoded, :atom_weight) == :bold
      assert Map.fetch!(decoded, :rgba_zero) == {:rgba, 0, 0, 0, 0}
      assert Map.fetch!(decoded, :rgba_max) == {:rgba, 255, 255, 255, 255}
      assert Map.fetch!(decoded, :rgba_mid) == {:rgba, 12, 34, 56, 200}
    end

    test "rejects invalid RGBA channel values on encode" do
      for bad_rgba <- [
            {:rgba, -1, 0, 0, 255},
            {:rgba, 256, 0, 0, 255},
            {:rgba, 0, 0, 0, 300}
          ] do
        assert {:error, _} = Protocol.encode_batch([{:update_props, 1, %{color: bad_rgba}}])
      end
    end
  end

  describe "atom table safety" do
    test "unknown atom value in binary returns error without creating an atom" do
      unknown = "vitro_never_created_atom_val_#{System.unique_integer([:positive])}_999"

      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end

      key = "title"
      prop = <<byte_size(key)::16, key::binary, 0x05, byte_size(unknown)::16, unknown::binary>>
      op = <<0x02, 1::32, 1::16, prop::binary>>
      packet = <<"VTR", 1::8, 1::32, op::binary>>

      assert {:error, {:unknown_atom, ^unknown}} = Protocol.decode_batch(packet)

      # Verify atom still does NOT exist
      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown) end
    end

    test "unknown prop key string does not create an atom on decode" do
      unknown_key = "vitro_never_created_prop_key_#{System.unique_integer([:positive])}_888"
      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown_key) end

      bin = Protocol.encode_batch!([{:update_props, 1, %{unknown_key => 123}}])
      assert {:ok, [{:update_props, 1, decoded}]} = Protocol.decode_batch(bin)
      assert Map.fetch!(decoded, unknown_key) == 123

      assert_raise ArgumentError, fn -> String.to_existing_atom(unknown_key) end
    end
  end

  describe "malformed, truncated, and corrupted mutation frames" do
    test "rejects empty and short headers" do
      for len <- 0..7 do
        assert {:error, _} = Protocol.decode_batch(:binary.copy(<<0>>, len))
      end
    end

    test "rejects wrong magic and wrong version" do
      assert {:error, _} = Protocol.decode_batch(<<"BAD", 1::8, 0::32>>)
      assert {:error, _} = Protocol.decode_batch(<<"vtr", 1::8, 0::32>>)
      assert {:error, {:unsupported_version, 0}} = Protocol.decode_batch(<<"VTR", 0::8, 0::32>>)
      assert {:error, {:unsupported_version, 2}} = Protocol.decode_batch(<<"VTR", 2::8, 0::32>>)

      assert {:error, {:unsupported_version, 255}} =
               Protocol.decode_batch(<<"VTR", 255::8, 0::32>>)
    end

    test "rejects trailing garbage bytes and mismatched op_count" do
      valid = Protocol.encode_batch!([{:create_node, 1, :view}])

      # Trailing garbage
      assert {:error, _} = Protocol.decode_batch(valid <> <<0>>)
      assert {:error, _} = Protocol.decode_batch(valid <> <<0x07, 1::32>>)

      # op_count larger than actual ops
      <<"VTR", 1::8, _count::32, body::binary>> = valid
      assert {:error, _} = Protocol.decode_batch(<<"VTR", 1::8, 2::32, body::binary>>)

      # op_count smaller than actual ops (trailing op becomes leftover)
      assert {:error, _} = Protocol.decode_batch(<<"VTR", 1::8, 0::32, body::binary>>)
    end

    test "rejects truncated binaries at EVERY byte offset without raising" do
      bin =
        Protocol.encode_batch!([
          {:create_node, 1, :window},
          {:update_props, 1,
           %{
             title: "Hi",
             visible: true,
             z_index: -5,
             opacity: 0.5,
             color: {:rgba, 1, 2, 3, 4},
             align: :center,
             min_width: nil
           }},
          {:set_frame, 1, 0.0, 0.0, 800.0, 600.0},
          {:insert_child, 1, 2, 0},
          {:remove_node, 1, 2},
          {:destroy_node, 2},
          {:commit_batch, 1}
        ])

      size = byte_size(bin)

      for len <- 0..(size - 1) do
        prefix = binary_part(bin, 0, len)
        assert {:error, _} = Protocol.decode_batch(prefix)
      end
    end

    test "rejects invalid opcodes, primitive tags, bool bytes, and value types" do
      # Unknown opcode 0x00, 0x08, 0x7F, 0x81, 0xFF
      for bad_op <- [0x00, 0x08, 0x7F, 0x81, 0xFF] do
        packet = <<"VTR", 1::8, 1::32, bad_op::8, 1::32>>
        assert {:error, _} = Protocol.decode_batch(packet)
      end

      # Unknown primitive tag in create_node
      for bad_tag <- [0x00, 0x08, 0xFF] do
        packet = <<"VTR", 1::8, 1::32, 0x01, 1::32, bad_tag::8>>
        assert {:error, _} = Protocol.decode_batch(packet)
      end

      # Invalid bool value in update_props (only 0 or 1 allowed)
      for bad_bool <- [2, 42, 255] do
        prop = <<7::16, "visible", 0x01, bad_bool::8>>
        packet = <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, prop::binary>>
        assert {:error, _} = Protocol.decode_batch(packet)
      end

      # Unknown val_type in update_props
      for bad_type <- [0x07, 0x99, 0xFF] do
        prop = <<5::16, "title", bad_type::8, 0::32>>
        packet = <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, prop::binary>>
        assert {:error, _} = Protocol.decode_batch(packet)
      end

      # Oversized length prefix (claims 1_000_000 bytes when only 3 remain)
      oversized_prop = <<5::16, "title", 0x04, 1_000_000::32, "abc">>
      oversized_packet = <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, oversized_prop::binary>>
      assert {:error, :truncated} = Protocol.decode_batch(oversized_packet)

      # Non-finite IEEE 754 NaN in SET_FRAME (float-32) and float-64 prop
      nan_f32 = <<0x7F, 0xC0, 0x00, 0x00>>

      nan_frame_packet =
        <<"VTR", 1::8, 1::32, 0x03, 1::32, nan_f32::binary, 0.0::float-32, 10.0::float-32,
          10.0::float-32>>

      assert {:error, :invalid_float} = Protocol.decode_batch(nan_frame_packet)

      nan_f64 = <<0x7F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00>>
      nan_prop = <<7::16, "opacity", 0x03, nan_f64::binary>>
      nan_prop_packet = <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, nan_prop::binary>>
      assert {:error, :invalid_float} = Protocol.decode_batch(nan_prop_packet)

      # Non-binary input and encode error paths
      assert {:error, :invalid_binary} = Protocol.decode_batch(nil)
      assert {:error, :invalid_binary} = Protocol.decode_batch(123)

      assert {:error, _} =
               Protocol.encode_batch([{:update_props, 1, %{n: 10_000_000_000_000_000_000}}])

      assert_raise ArgumentError, fn -> Protocol.encode_batch!([{:create_node, 1, :bad_prim}]) end
    end
  end

  describe "Vitro.Protocol.Event encode/decode" do
    test "round-trips all 10 event opcodes" do
      events = [
        %Event{
          type: :pointer_down,
          node_id: 10,
          data: %{x: 12.5, y: 34.25, button: 1, modifiers: 0x05}
        },
        %Event{
          type: :pointer_up,
          node_id: 10,
          data: %{x: 12.5, y: 34.25, button: 1, modifiers: 0x00}
        },
        %Event{
          type: :pointer_move,
          node_id: 10,
          data: %{x: 99.0, y: 101.5, button: 0, modifiers: 0x02}
        },
        %Event{
          type: :key_down,
          node_id: 20,
          data: %{key_code: 65, modifiers: 0x01, text: "A"}
        },
        %Event{
          type: :key_up,
          node_id: 20,
          data: %{key_code: 27, modifiers: 0x00, text: ""}
        },
        %Event{
          type: :text_changed,
          node_id: 21,
          data: %{text: "hello 世界 🎉"}
        },
        %Event{type: :text_changed, node_id: 22, data: %{text: ""}},
        %Event{type: :focus_changed, node_id: 23, data: %{focused: true}},
        %Event{type: :focus_changed, node_id: 23, data: %{focused: false}},
        %Event{type: :scroll, node_id: 30, data: %{scroll_x: -10.5, scroll_y: 250.25}},
        %Event{type: :window_resize, node_id: 1, data: %{width: 1280.0, height: 720.0}},
        %Event{type: :window_close, node_id: 1, data: %{}}
      ]

      for event <- events do
        assert {:ok, iodata} = Event.encode(event)
        bin = IO.iodata_to_binary(iodata)
        assert Event.encode!(event) == bin
        assert {:ok, decoded} = Event.decode(bin)
        assert decoded.type == event.type
        assert decoded.node_id == event.node_id

        case event.type do
          type when type in [:pointer_down, :pointer_up, :pointer_move] ->
            assert_in_delta decoded.data.x, event.data.x, 1.0e-5
            assert_in_delta decoded.data.y, event.data.y, 1.0e-5
            assert decoded.data.button == event.data.button
            assert decoded.data.modifiers == event.data.modifiers

          :scroll ->
            assert_in_delta decoded.data.scroll_x, event.data.scroll_x, 1.0e-5
            assert_in_delta decoded.data.scroll_y, event.data.scroll_y, 1.0e-5

          :window_resize ->
            assert_in_delta decoded.data.width, event.data.width, 1.0e-5
            assert_in_delta decoded.data.height, event.data.height, 1.0e-5

          _ ->
            assert decoded.data == event.data
        end
      end
    end

    test "rejects malformed, truncated, trailing-byte, and invalid event binaries" do
      assert {:error, _} = Event.decode(<<>>)

      # Unknown event opcodes
      for bad_op <- [0x01, 0x80, 0x8B, 0xFF] do
        assert {:error, _} = Event.decode(<<bad_op::8, 1::32>>)
      end

      # Invalid focus_changed boolean byte
      for bad_focused <- [2, 3, 255] do
        assert {:error, _} = Event.decode(<<0x87, 1::32, bad_focused::8>>)
      end

      # Trailing garbage and truncation at every byte offset across representative events
      sample_events = [
        %Event{type: :pointer_down, node_id: 1, data: %{x: 1.0, y: 2.0, button: 1, modifiers: 0}},
        %Event{type: :key_down, node_id: 2, data: %{key_code: 13, modifiers: 0, text: "abc"}},
        %Event{type: :text_changed, node_id: 3, data: %{text: "hello"}},
        %Event{type: :focus_changed, node_id: 4, data: %{focused: true}},
        %Event{type: :scroll, node_id: 5, data: %{scroll_x: 1.0, scroll_y: 2.0}},
        %Event{type: :window_resize, node_id: 6, data: %{width: 800.0, height: 600.0}},
        %Event{type: :window_close, node_id: 7, data: %{}}
      ]

      for event <- sample_events do
        bin = Event.encode!(event)
        assert {:error, _} = Event.decode(bin <> <<0>>)

        for len <- 0..(byte_size(bin) - 1) do
          assert {:error, _} = Event.decode(binary_part(bin, 0, len))
        end
      end

      # Non-finite float32 in pointer/scroll/window_resize and non-binary input
      nan_f32 = <<0x7F, 0xC0, 0x00, 0x00>>

      assert {:error, :invalid_float} =
               Event.decode(<<0x81, 1::32, nan_f32::binary, 0.0::float-32, 1::8, 0::8>>)

      assert {:error, :invalid_float} =
               Event.decode(<<0x88, 1::32, nan_f32::binary, 0.0::float-32>>)

      assert {:error, :invalid_binary} = Event.decode(:not_a_binary)

      assert_raise ArgumentError, fn ->
        Event.encode!(%Event{type: :unknown, node_id: 1, data: %{}})
      end
    end
  end
end
