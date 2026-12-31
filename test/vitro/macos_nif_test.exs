defmodule Vitro.MacOSNIFTest do
  use ExUnit.Case, async: true

  @moduletag :macos

  alias Vitro.Driver.MacOS.NIF
  alias Vitro.Protocol
  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  describe "NIF availability and ABI version" do
    test "NIF loads cleanly and reports ABI version 1" do
      assert NIF.loaded?() == true
      assert NIF.abi_version() == 1
    end
  end

  describe "validate_batch/1 parity and memory safety" do
    test "accepts empty batch and full batch covering all 7 opcodes and 7 value types" do
      assert :ok = NIF.validate_batch(Protocol.encode_batch!([]))

      _atoms = [:normal, :bold, :center, :contain, :vertical]

      ops = [
        {:create_node, 1, :window},
        {:create_node, 2, :view},
        {:create_node, 3, :text},
        {:create_node, 4, :text_input},
        {:create_node, 5, :image},
        {:create_node, 6, :scroll_view},
        {:create_node, 7, :canvas},
        {:update_props, 1,
         %{
           title: "Vitro macOS 🚀",
           resizable: true,
           visible: false,
           z_index: -42,
           max_int: 9_223_372_036_854_775_807,
           min_int: -9_223_372_036_854_775_808,
           opacity: 0.85,
           background_color: {:rgba, 12, 34, 56, 255},
           align: :center,
           min_width: nil,
           raw: <<0, 1, 2, 255>>
         }},
        {:set_frame, 2, 10.5, 20.25, 320.0, 240.0},
        {:insert_child, 1, 2, 0},
        {:insert_child, 2, 3, 0},
        {:remove_node, 2, 3},
        {:destroy_node, 7},
        {:commit_batch, 1}
      ]

      bin = Protocol.encode_batch!(ops)
      assert :ok = NIF.validate_batch(bin)
    end

    test "rejects malformed headers, wrong version, trailing bytes, invalid tags/bools, and every truncation offset" do
      for len <- 0..7 do
        assert {:error, code} = NIF.validate_batch(:binary.copy(<<0>>, len))
        assert is_integer(code) and code < 0
      end

      # Wrong magic & unsupported version
      assert {:error, _} = NIF.validate_batch(<<"BAD", 1::8, 0::32>>)
      assert {:error, _} = NIF.validate_batch(<<"VTR", 0::8, 0::32>>)
      assert {:error, _} = NIF.validate_batch(<<"VTR", 2::8, 0::32>>)

      valid =
        Protocol.encode_batch!([
          {:create_node, 1, :window},
          {:update_props, 1,
           %{
             title: "Hi",
             visible: true,
             count: 42,
             scale: 1.5,
             align: :center,
             bg: {:rgba, 1, 2, 3, 4},
             extra: nil
           }},
          {:set_frame, 1, 0.0, 0.0, 800.0, 600.0},
          {:insert_child, 1, 2, 0},
          {:remove_node, 1, 2},
          {:destroy_node, 2},
          {:commit_batch, 1}
        ])

      # Truncation at every byte offset
      for len <- 0..(byte_size(valid) - 1) do
        assert {:error, code} = NIF.validate_batch(binary_part(valid, 0, len))
        assert is_integer(code) and code < 0
      end

      # Trailing garbage
      assert {:error, _} = NIF.validate_batch(valid <> <<0>>)

      # Mismatched op_count
      <<"VTR", 1::8, _count::32, body::binary>> = Protocol.encode_batch!([{:commit_batch, 1}])
      assert {:error, _} = NIF.validate_batch(<<"VTR", 1::8, 2::32, body::binary>>)
      assert {:error, _} = NIF.validate_batch(<<"VTR", 1::8, 0::32, body::binary>>)

      # Invalid primitive tag, opcode, bool byte, val_type
      assert {:error, _} = NIF.validate_batch(<<"VTR", 1::8, 1::32, 0x01, 1::32, 0x00>>)
      assert {:error, _} = NIF.validate_batch(<<"VTR", 1::8, 1::32, 0x01, 1::32, 0x08>>)
      assert {:error, _} = NIF.validate_batch(<<"VTR", 1::8, 1::32, 0x7F, 1::32>>)

      bad_bool_prop = <<7::16, "visible", 0x01, 2::8>>

      assert {:error, _} =
               NIF.validate_batch(
                 <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, bad_bool_prop::binary>>
               )

      bad_val_prop = <<5::16, "title", 0x09, 0::32>>

      assert {:error, _} =
               NIF.validate_batch(
                 <<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, bad_val_prop::binary>>
               )

      # Non-finite IEEE 754 NaN floats rejected safely by C decoder
      nan_f32 = <<0x7F, 0xC0, 0x00, 0x00>>

      assert {:error, _} =
               NIF.validate_batch(
                 <<"VTR", 1::8, 1::32, 0x03, 1::32, nan_f32::binary, 0.0::float-32,
                   10.0::float-32, 10.0::float-32>>
               )

      nan_f64 = <<0x7F, 0xF8, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00>>
      nan_prop = <<7::16, "opacity", 0x03, nan_f64::binary>>

      assert {:error, _} =
               NIF.validate_batch(<<"VTR", 1::8, 1::32, 0x02, 1::32, 1::16, nan_prop::binary>>)

      # Invalid arguments raise ArgumentError cleanly
      assert_raise ArgumentError, fn -> NIF.validate_batch(:not_a_binary) end
      assert_raise ArgumentError, fn -> NIF.measure_text_batch([{"bad"}]) end
    end
  end

  describe "CoreText measure_text_batch/1 and measure_batch/1" do
    test "measures empty string, single line, multiline, wrapping, font sizes, and weights" do
      assert [] = NIF.measure_batch([])
      assert {:ok, []} = NIF.measure_text_batch([])

      q_empty = Query.new(text: "", font_size: 14.0, line_height: 1.2)
      q_small = Query.new(text: "Hello CoreText", font_size: 12.0, line_height: 1.2)
      q_large = Query.new(text: "Hello CoreText", font_size: 28.0, line_height: 1.2)
      q_bold = Query.new(text: "Hello CoreText", font_size: 14.0, font_weight: :bold)
      q_multi = Query.new(text: "Line 1\nLine 2\nLine 3", font_size: 14.0, line_height: 1.2)

      long_text = "The quick brown fox jumps over the lazy dog repeatedly in CoreText"
      q_unwrapped = Query.new(text: long_text, font_size: 14.0, max_width: :infinity)
      q_wrapped = Query.new(text: long_text, font_size: 14.0, max_width: 90.0)

      results =
        NIF.measure_batch([q_empty, q_small, q_large, q_bold, q_multi, q_unwrapped, q_wrapped])

      assert [
               %Result{} = r_empty,
               %Result{} = r_small,
               %Result{} = r_large,
               %Result{} = r_bold,
               %Result{} = r_multi,
               %Result{} = r_unwrapped,
               %Result{} = r_wrapped
             ] = results

      assert r_empty.width == 0.0
      assert r_empty.line_count == 1
      assert r_empty.height > 0.0
      assert r_empty.baseline > 0.0

      assert r_small.width > 0.0
      assert r_small.height > 0.0
      assert r_small.baseline > 0.0
      assert r_small.line_count == 1

      # Larger font size yields strictly larger width, height, and baseline
      assert r_large.width > r_small.width
      assert r_large.height > r_small.height
      assert r_large.baseline > r_small.baseline

      assert r_bold.width > 0.0
      assert r_bold.line_count == 1

      assert r_multi.line_count == 3
      assert r_multi.height > r_small.height

      assert r_unwrapped.line_count == 1
      assert r_wrapped.line_count > 1
      assert r_wrapped.width <= 90.5
      assert r_wrapped.height > r_unwrapped.height
    end

    test "supports 50 concurrent CoreText NIF calls safely across schedulers" do
      queries =
        for i <- 1..10 do
          Query.new(
            text: "Concurrent CoreText measurement #{i}",
            font_size: 14.0,
            font_weight: Enum.at([:regular, :bold, :medium, :light, :semibold], rem(i, 5))
          )
        end

      expected = NIF.measure_batch(queries)
      assert length(expected) == 10

      tasks =
        for _ <- 1..50 do
          Task.async(fn ->
            got = NIF.measure_batch(queries)
            assert got == expected
            :ok
          end)
        end

      assert Enum.all?(Task.await_many(tasks, 10_000), &(&1 == :ok))
    end
  end
end
