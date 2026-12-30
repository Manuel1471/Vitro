defmodule Vitro.Protocol.Event do
  @moduledoc """
  Binary wire protocol v1 encoder and decoder for native OS events (`0x81..0x8A`).
  """

  @op_pointer_down 0x81
  @op_pointer_up 0x82
  @op_pointer_move 0x83
  @op_key_down 0x84
  @op_key_up 0x85
  @op_text_changed 0x86
  @op_focus_changed 0x87
  @op_scroll 0x88
  @op_window_resize 0x89
  @op_window_close 0x8A

  @max_u16 0xFFFF
  @max_u32 0xFFFFFFFF

  @typedoc "Supported native event type atom."
  @type event_type ::
          :pointer_down
          | :pointer_up
          | :pointer_move
          | :key_down
          | :key_up
          | :text_changed
          | :focus_changed
          | :scroll
          | :window_resize
          | :window_close

  @typedoc "Decoded native UI event struct."
  @type t :: %__MODULE__{
          type: event_type(),
          node_id: non_neg_integer(),
          data: map()
        }

  defstruct [:type, :node_id, data: %{}]

  defguardp is_u32(val) when is_integer(val) and val >= 0 and val <= @max_u32
  defguardp is_u8(val) when is_integer(val) and val >= 0 and val <= 255

  @doc """
  Encodes a `%Vitro.Protocol.Event{}` struct into `iodata()`.
  """
  @spec encode(t()) :: {:ok, iodata()} | {:error, term()}
  def encode(%__MODULE__{type: type, node_id: node_id, data: data})
      when is_u32(node_id) and is_map(data) do
    encode_event(type, node_id, data)
  end

  def encode(other), do: {:error, {:invalid_event, other}}

  @doc """
  Encodes a `%Vitro.Protocol.Event{}` struct into a `binary()`, raising `ArgumentError` on error.
  """
  @spec encode!(t()) :: binary()
  def encode!(event) do
    case encode(event) do
      {:ok, iodata} -> IO.iodata_to_binary(iodata)
      {:error, reason} -> raise ArgumentError, "failed to encode Vitro event: #{inspect(reason)}"
    end
  end

  @doc """
  Decodes an incoming binary OS event packet into `%Vitro.Protocol.Event{}`.

  Rejects truncated payloads, invalid field values, unknown opcodes, and
  trailing bytes without raising.
  """
  @spec decode(term()) :: {:ok, t()} | {:error, term()}
  def decode(<<op::8, node_id::32, x::float-32, y::float-32, button::8, modifiers::8>>)
      when op in [@op_pointer_down, @op_pointer_up, @op_pointer_move] do
    {:ok,
     %__MODULE__{
       type: pointer_type(op),
       node_id: node_id,
       data: %{x: x, y: y, button: button, modifiers: modifiers}
     }}
  end

  def decode(
        <<op::8, node_id::32, key_code::32, modifiers::8, text_len::16,
          text::binary-size(text_len)>>
      )
      when op in [@op_key_down, @op_key_up] do
    {:ok,
     %__MODULE__{
       type: key_type(op),
       node_id: node_id,
       data: %{key_code: key_code, modifiers: modifiers, text: text}
     }}
  end

  def decode(<<@op_text_changed, node_id::32, text_len::32, text::binary-size(text_len)>>) do
    {:ok, %__MODULE__{type: :text_changed, node_id: node_id, data: %{text: text}}}
  end

  def decode(<<@op_focus_changed, node_id::32, focused::8>>) when focused in [0, 1] do
    {:ok, %__MODULE__{type: :focus_changed, node_id: node_id, data: %{focused: focused == 1}}}
  end

  def decode(<<@op_focus_changed, _node_id::32, focused::8>>) do
    {:error, {:invalid_focused_flag, focused}}
  end

  def decode(<<@op_scroll, node_id::32, scroll_x::float-32, scroll_y::float-32>>) do
    {:ok,
     %__MODULE__{
       type: :scroll,
       node_id: node_id,
       data: %{scroll_x: scroll_x, scroll_y: scroll_y}
     }}
  end

  def decode(<<@op_window_resize, node_id::32, width::float-32, height::float-32>>) do
    {:ok,
     %__MODULE__{
       type: :window_resize,
       node_id: node_id,
       data: %{width: width, height: height}
     }}
  end

  def decode(<<@op_window_close, node_id::32>>) do
    {:ok, %__MODULE__{type: :window_close, node_id: node_id, data: %{}}}
  end

  def decode(<<op::8, _rest::binary>> = bin)
      when op in [
             @op_pointer_down,
             @op_pointer_up,
             @op_pointer_move,
             @op_key_down,
             @op_key_up,
             @op_text_changed,
             @op_focus_changed,
             @op_scroll,
             @op_window_resize,
             @op_window_close
           ] do
    classify_payload_error(op, bin)
  end

  def decode(<<op::8, _rest::binary>>), do: {:error, {:unknown_event_opcode, op}}
  def decode(bin) when is_binary(bin), do: {:error, :truncated}
  def decode(_other), do: {:error, :invalid_binary}

  # --- Encoding Helpers ---

  defp encode_event(type, node_id, %{x: x, y: y, button: button, modifiers: modifiers})
       when type in [:pointer_down, :pointer_up, :pointer_move] and is_number(x) and is_number(y) and
              is_u8(button) and is_u8(modifiers) do
    op = pointer_opcode(type)
    encode_float32(<<op::8, node_id::32>>, [x, y], <<button::8, modifiers::8>>)
  end

  defp encode_event(type, node_id, %{key_code: key_code, modifiers: modifiers, text: text})
       when type in [:key_down, :key_up] and is_u32(key_code) and is_u8(modifiers) and
              is_binary(text) do
    len = byte_size(text)

    if len <= @max_u16 do
      op = key_opcode(type)
      {:ok, [<<op::8, node_id::32, key_code::32, modifiers::8, len::16>>, text]}
    else
      {:error, {:text_too_long, len}}
    end
  end

  defp encode_event(:text_changed, node_id, %{text: text}) when is_binary(text) do
    len = byte_size(text)

    if len <= @max_u32 do
      {:ok, [<<@op_text_changed, node_id::32, len::32>>, text]}
    else
      {:error, {:text_too_long, len}}
    end
  end

  defp encode_event(:focus_changed, node_id, %{focused: focused}) when is_boolean(focused) do
    flag = if focused, do: 1, else: 0
    {:ok, <<@op_focus_changed, node_id::32, flag::8>>}
  end

  defp encode_event(:scroll, node_id, %{scroll_x: sx, scroll_y: sy})
       when is_number(sx) and is_number(sy) do
    encode_float32(<<@op_scroll, node_id::32>>, [sx, sy], <<>>)
  end

  defp encode_event(:window_resize, node_id, %{width: w, height: h})
       when is_number(w) and is_number(h) do
    encode_float32(<<@op_window_resize, node_id::32>>, [w, h], <<>>)
  end

  defp encode_event(:window_close, node_id, data) when map_size(data) == 0 do
    {:ok, <<@op_window_close, node_id::32>>}
  end

  defp encode_event(type, _node_id, data) do
    {:error, {:invalid_event_payload, type, data}}
  end

  defp encode_float32(prefix, [a, b], suffix) do
    {:ok, <<prefix::binary, a * 1.0::float-32, b * 1.0::float-32, suffix::binary>>}
  rescue
    ArgumentError -> {:error, {:invalid_float32, {a, b}}}
  end

  defp pointer_opcode(:pointer_down), do: @op_pointer_down
  defp pointer_opcode(:pointer_up), do: @op_pointer_up
  defp pointer_opcode(:pointer_move), do: @op_pointer_move

  defp pointer_type(@op_pointer_down), do: :pointer_down
  defp pointer_type(@op_pointer_up), do: :pointer_up
  defp pointer_type(@op_pointer_move), do: :pointer_move

  defp key_opcode(:key_down), do: @op_key_down
  defp key_opcode(:key_up), do: @op_key_up

  defp key_type(@op_key_down), do: :key_down
  defp key_type(@op_key_up), do: :key_up

  # --- Decoding Error Classification ---

  defp classify_payload_error(op, bin)
       when op in [@op_pointer_down, @op_pointer_up, @op_pointer_move] do
    classify_fixed_or_float(bin, 15)
  end

  defp classify_payload_error(
         op,
         <<_op::8, _node_id::32, _kc::32, _mod::8, text_len::16, rest::binary>>
       )
       when op in [@op_key_down, @op_key_up] do
    classify_varlen_error(byte_size(rest), text_len)
  end

  defp classify_payload_error(
         @op_text_changed,
         <<_op::8, _node_id::32, text_len::32, rest::binary>>
       ) do
    classify_varlen_error(byte_size(rest), text_len)
  end

  defp classify_payload_error(@op_focus_changed, bin), do: classify_exact_len(bin, 6)

  defp classify_payload_error(op, bin) when op in [@op_scroll, @op_window_resize] do
    classify_fixed_or_float(bin, 13)
  end

  defp classify_payload_error(@op_window_close, bin), do: classify_exact_len(bin, 5)

  defp classify_payload_error(_op, _bin), do: {:error, :truncated}

  defp classify_fixed_or_float(bin, expected_len) do
    size = byte_size(bin)

    cond do
      size < expected_len -> {:error, :truncated}
      size > expected_len -> {:error, {:trailing_bytes, size - expected_len}}
      true -> {:error, :invalid_float}
    end
  end

  defp classify_exact_len(bin, expected_len) do
    size = byte_size(bin)

    if size < expected_len do
      {:error, :truncated}
    else
      {:error, {:trailing_bytes, size - expected_len}}
    end
  end

  defp classify_varlen_error(actual, expected) when actual < expected, do: {:error, :truncated}

  defp classify_varlen_error(actual, expected),
    do: {:error, {:trailing_bytes, actual - expected}}
end
