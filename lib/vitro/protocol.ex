defmodule Vitro.Protocol do
  @moduledoc """
  Big-Endian binary wire protocol v1 encoder and decoder for Vitro mutation batches.

  Frames use an 8-byte header `<<"VTR", 1::8, op_count::32>>` followed by
  `op_count` contiguous operations. Encoding produces iolists for zero-copy
  BEAM transmission, and decoding enforces strict framing and atom-table safety.
  """

  alias Vitro.Primitive

  @magic "VTR"
  @version 1

  @op_create_node 0x01
  @op_update_props 0x02
  @op_set_frame 0x03
  @op_insert_child 0x04
  @op_remove_node 0x05
  @op_destroy_node 0x06
  @op_commit_batch 0x07

  @val_nil 0x00
  @val_bool 0x01
  @val_int64 0x02
  @val_float64 0x03
  @val_binary 0x04
  @val_atom 0x05
  @val_rgba 0x06

  @max_u16 0xFFFF
  @max_u32 0xFFFFFFFF
  @min_i64 -0x8000000000000000
  @max_i64 0x7FFFFFFFFFFFFFFF
  @inline_binary_threshold 64

  @typedoc "Unsigned 32-bit node identifier."
  @type node_id :: non_neg_integer()

  @typedoc "RGBA 8-bit per channel tuple."
  @type rgba :: {:rgba, 0..255, 0..255, 0..255, 0..255}

  @typedoc "Supported property value in `UPDATE_PROPS`."
  @type prop_value :: nil | boolean() | integer() | float() | binary() | atom() | rgba()

  @typedoc "Property collection accepted by `:update_props`."
  @type props ::
          %{optional(atom() | String.t()) => prop_value()} | [{atom() | String.t(), prop_value()}]

  @typedoc "Mutation operation tuple."
  @type op ::
          {:create_node, node_id(), Primitive.t()}
          | {:update_props, node_id(), props()}
          | {:set_frame, node_id(), number(), number(), number(), number()}
          | {:insert_child, node_id(), node_id(), non_neg_integer()}
          | {:remove_node, node_id(), node_id()}
          | {:destroy_node, node_id()}
          | {:commit_batch, non_neg_integer()}

  defguardp is_u32(val) when is_integer(val) and val >= 0 and val <= @max_u32
  defguardp is_u8(val) when is_integer(val) and val >= 0 and val <= 255

  @doc """
  Encodes a list of mutation operations into a protocol v1 `iodata()` frame.
  """
  @spec encode_batch([op()]) :: {:ok, iodata()} | {:error, term()}
  def encode_batch(ops) when is_list(ops) do
    case encode_ops(ops, 0, []) do
      {:ok, count, encoded_ops} ->
        if count <= @max_u32 do
          # Big-Endian header matches the C ABI decoder (c_src/vitro_protocol.c).
          header = <<@magic, @version::8, count::32>>
          {:ok, [header | encoded_ops]}
        else
          {:error, {:too_many_ops, count}}
        end

      {:error, _reason} = error ->
        error
    end
  end

  def encode_batch(other), do: {:error, {:invalid_batch, other}}

  @doc """
  Encodes a list of mutation operations into a flat `binary()`, raising `ArgumentError` on error.
  """
  @spec encode_batch!([op()]) :: binary()
  def encode_batch!(ops) do
    case encode_batch(ops) do
      {:ok, iodata} -> IO.iodata_to_binary(iodata)
      {:error, reason} -> raise ArgumentError, "failed to encode Vitro batch: #{inspect(reason)}"
    end
  end

  @doc """
  Decodes a protocol v1 binary frame into a list of mutation operations.

  Never raises on truncated, malformed, or corrupted binaries and guards against
  atom-table exhaustion when decoding property keys and atom values.
  """
  @spec decode_batch(term()) :: {:ok, [op()]} | {:error, term()}
  def decode_batch(bin) when is_binary(bin) do
    decode_batch_bin(bin)
  end

  def decode_batch(_other) do
    {:error, :invalid_binary}
  end

  defp decode_batch_bin(<<@magic, @version::8, 0::32>>) do
    {:ok, []}
  end

  defp decode_batch_bin(<<@magic, @version::8, 0::32, rest::binary>>) do
    {:error, {:trailing_bytes, byte_size(rest)}}
  end

  defp decode_batch_bin(<<@magic, @version::8, op_count::32, payload::binary>>) do
    decode_ops(payload, op_count, [])
  end

  defp decode_batch_bin(<<@magic, version::8, _op_count::32, _payload::binary>>) do
    {:error, {:unsupported_version, version}}
  end

  defp decode_batch_bin(<<a::8, b::8, c::8, _rest::binary>>)
       when a != ?V or b != ?T or c != ?R do
    {:error, :invalid_magic}
  end

  defp decode_batch_bin(_truncated) do
    {:error, :truncated}
  end

  # --- Operation Encoding ---

  defp encode_ops([], count, acc), do: {:ok, count, :lists.reverse(acc)}

  defp encode_ops([op | rest], count, acc) do
    case encode_op(op) do
      {:ok, encoded} -> encode_ops(rest, count + 1, [encoded | acc])
      {:error, _reason} = error -> error
    end
  end

  defp encode_op({:create_node, node_id, primitive}) when is_u32(node_id) do
    case Primitive.to_tag(primitive) do
      {:ok, tag} -> {:ok, <<@op_create_node, node_id::32, tag::8>>}
      {:error, _reason} = error -> error
    end
  end

  defp encode_op({:update_props, node_id, props})
       when is_u32(node_id) and is_map(props) do
    count = map_size(props)

    cond do
      count == 0 ->
        {:ok, <<@op_update_props, node_id::32, 0::16>>}

      count <= @max_u16 ->
        encode_prop_map(:maps.next(:maps.iterator(props)), node_id, count, [])

      true ->
        {:error, {:too_many_props, count}}
    end
  end

  defp encode_op({:update_props, node_id, []}) when is_u32(node_id) do
    {:ok, <<@op_update_props, node_id::32, 0::16>>}
  end

  defp encode_op({:update_props, node_id, props})
       when is_u32(node_id) and is_list(props) do
    encode_props_list_op(node_id, props)
  end

  defp encode_op({:set_frame, node_id, x, y, w, h})
       when is_u32(node_id) and is_number(x) and is_number(y) and is_number(w) and is_number(h) do
    encode_float32_quad(node_id, x, y, w, h)
  end

  defp encode_op({:insert_child, parent_id, child_id, index})
       when is_u32(parent_id) and is_u32(child_id) and is_u32(index) do
    {:ok, <<@op_insert_child, parent_id::32, child_id::32, index::32>>}
  end

  defp encode_op({:remove_node, parent_id, child_id})
       when is_u32(parent_id) and is_u32(child_id) do
    {:ok, <<@op_remove_node, parent_id::32, child_id::32>>}
  end

  defp encode_op({:destroy_node, node_id}) when is_u32(node_id) do
    {:ok, <<@op_destroy_node, node_id::32>>}
  end

  defp encode_op({:commit_batch, batch_id}) when is_u32(batch_id) do
    {:ok, <<@op_commit_batch, batch_id::32>>}
  end

  defp encode_op(op), do: {:error, {:invalid_op, op}}

  defp encode_float32_quad(node_id, x, y, w, h) do
    bin =
      <<@op_set_frame, node_id::32, x::float-32, y::float-32, w::float-32, h::float-32>>

    {:ok, bin}
  rescue
    ArgumentError -> {:error, {:invalid_frame_floats, {x, y, w, h}}}
  end

  defp encode_prop_map(:none, node_id, count, acc) do
    {:ok, [<<@op_update_props, node_id::32, count::16>> | :lists.reverse(acc)]}
  end

  defp encode_prop_map({key, value, next_iter}, node_id, count, acc) do
    case encode_prop_entry(key, value, acc) do
      {:ok, next_acc} -> encode_prop_map(:maps.next(next_iter), node_id, count, next_acc)
      {:error, _reason} = error -> error
    end
  end

  defp encode_props_list_op(node_id, prop_list) do
    case encode_prop_entries(prop_list, 0, []) do
      {:ok, count, encoded_props} ->
        if count <= @max_u16 do
          {:ok, [<<@op_update_props, node_id::32, count::16>> | encoded_props]}
        else
          {:error, {:too_many_props, count}}
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp encode_prop_entries([], count, acc), do: {:ok, count, :lists.reverse(acc)}

  defp encode_prop_entries([{key, value} | rest], count, acc) do
    case encode_prop_entry(key, value, acc) do
      {:ok, next_acc} -> encode_prop_entries(rest, count + 1, next_acc)
      {:error, _reason} = error -> error
    end
  end

  defp encode_prop_entries([other | _rest], _count, _acc) do
    {:error, {:invalid_prop_entry, other}}
  end

  defp encode_prop_entries(improper, _count, _acc) do
    {:error, {:invalid_props, improper}}
  end

  defp encode_prop_entry(key, value, acc) do
    with {:ok, key_bin, key_len} <- encode_prop_key(key) do
      encode_prop_value_into(key_bin, key_len, value, acc)
    end
  end

  defp encode_prop_key(key) when is_atom(key) do
    encode_prop_key(:erlang.atom_to_binary(key, :utf8))
  end

  defp encode_prop_key(key) when is_binary(key) do
    len = byte_size(key)

    if len <= @max_u16 do
      {:ok, key, len}
    else
      {:error, {:key_too_long, len}}
    end
  end

  defp encode_prop_key(other), do: {:error, {:invalid_prop_key, other}}

  defp encode_prop_value_into(key_bin, key_len, nil, acc) do
    {:ok, [<<key_len::16, key_bin::binary, @val_nil>> | acc]}
  end

  defp encode_prop_value_into(key_bin, key_len, false, acc) do
    {:ok, [<<key_len::16, key_bin::binary, @val_bool, 0::8>> | acc]}
  end

  defp encode_prop_value_into(key_bin, key_len, true, acc) do
    {:ok, [<<key_len::16, key_bin::binary, @val_bool, 1::8>> | acc]}
  end

  defp encode_prop_value_into(key_bin, key_len, val, acc) when is_integer(val) do
    if val >= @min_i64 and val <= @max_i64 do
      {:ok, [<<key_len::16, key_bin::binary, @val_int64, val::signed-64>> | acc]}
    else
      {:error, {:integer_out_of_range, val}}
    end
  end

  defp encode_prop_value_into(key_bin, key_len, val, acc) when is_float(val) do
    {:ok, [<<key_len::16, key_bin::binary, @val_float64, val::float-64>> | acc]}
  end

  defp encode_prop_value_into(key_bin, key_len, val, acc) when is_binary(val) do
    len = byte_size(val)

    cond do
      len <= @inline_binary_threshold ->
        # Copy small binaries inline to avoid fragmenting the iolist with tiny segments.
        {:ok, [<<key_len::16, key_bin::binary, @val_binary, len::32, val::binary>> | acc]}

      len <= @max_u32 ->
        # Keep large payloads as separate refc iolist segments for zero-copy Port writes.
        # Push val then header so :lists.reverse(acc) restores [header, val].
        {:ok, [val, <<key_len::16, key_bin::binary, @val_binary, len::32>> | acc]}

      true ->
        {:error, {:binary_too_long, len}}
    end
  end

  defp encode_prop_value_into(key_bin, key_len, val, acc) when is_atom(val) do
    bin = :erlang.atom_to_binary(val, :utf8)
    len = byte_size(bin)

    if len <= @max_u16 do
      {:ok, [<<key_len::16, key_bin::binary, @val_atom, len::16, bin::binary>> | acc]}
    else
      {:error, {:atom_too_long, len}}
    end
  end

  defp encode_prop_value_into(key_bin, key_len, {:rgba, r, g, b, a}, acc)
       when is_u8(r) and is_u8(g) and is_u8(b) and is_u8(a) do
    {:ok, [<<key_len::16, key_bin::binary, @val_rgba, r::8, g::8, b::8, a::8>> | acc]}
  end

  defp encode_prop_value_into(_key_bin, _key_len, {:rgba, _, _, _, _} = rgba, _acc) do
    {:error, {:invalid_rgba, rgba}}
  end

  defp encode_prop_value_into(_key_bin, _key_len, other, _acc) do
    {:error, {:unsupported_prop_value, other}}
  end

  # --- Operation Decoding (match-context reusing tail recursion) ---

  # Tail-recursive binary matching keeps a single BEAM match context across the
  # entire frame without allocating intermediate sub-binaries.
  defp decode_ops(<<@op_create_node, node_id::32, tag::8, rest::binary>>, remaining, acc) do
    case Primitive.from_tag(tag) do
      {:ok, primitive} ->
        op = {:create_node, node_id, primitive}

        if remaining == 1 do
          finish_decode_ops(rest, [op | acc])
        else
          decode_ops(rest, remaining - 1, [op | acc])
        end

      {:error, _reason} = error ->
        error
    end
  end

  defp decode_ops(
         <<@op_update_props, node_id::32, 0::16, rest::binary>>,
         remaining,
         acc
       ) do
    op = {:update_props, node_id, %{}}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(
         <<@op_update_props, node_id::32, prop_count::16, rest::binary>>,
         remaining,
         acc
       ) do
    decode_props(rest, prop_count, %{}, node_id, remaining, acc)
  end

  defp decode_ops(
         <<@op_set_frame, node_id::32, x::float-32, y::float-32, w::float-32, h::float-32,
           rest::binary>>,
         remaining,
         acc
       ) do
    op = {:set_frame, node_id, x, y, w, h}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(
         <<@op_set_frame, _node_id::32, _::binary-size(16), _rest::binary>>,
         _remaining,
         _acc
       ) do
    {:error, :invalid_float}
  end

  defp decode_ops(
         <<@op_insert_child, parent_id::32, child_id::32, index::32, rest::binary>>,
         remaining,
         acc
       ) do
    op = {:insert_child, parent_id, child_id, index}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(
         <<@op_remove_node, parent_id::32, child_id::32, rest::binary>>,
         remaining,
         acc
       ) do
    op = {:remove_node, parent_id, child_id}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(<<@op_destroy_node, node_id::32, rest::binary>>, remaining, acc) do
    op = {:destroy_node, node_id}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(<<@op_commit_batch, batch_id::32, rest::binary>>, remaining, acc) do
    op = {:commit_batch, batch_id}

    if remaining == 1 do
      finish_decode_ops(rest, [op | acc])
    else
      decode_ops(rest, remaining - 1, [op | acc])
    end
  end

  defp decode_ops(<<op::8, _rest::binary>>, _remaining, _acc)
       when op not in [
              @op_create_node,
              @op_update_props,
              @op_set_frame,
              @op_insert_child,
              @op_remove_node,
              @op_destroy_node,
              @op_commit_batch
            ] do
    {:error, {:unknown_opcode, op}}
  end

  defp decode_ops(_bin, _remaining, _acc) do
    {:error, :truncated}
  end

  defp finish_decode_ops(<<>>, acc), do: {:ok, :lists.reverse(acc)}

  defp finish_decode_ops(<<_::8, _::binary>> = rest, _acc),
    do: {:error, {:trailing_bytes, byte_size(rest)}}

  defp decode_props(
         <<key_len::16, key_bin::binary-size(key_len), @val_nil, rest::binary>>,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), nil)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_props(
         <<key_len::16, key_bin::binary-size(key_len), val_type::8, rest::binary>>,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    decode_prop_and_continue(
      rest,
      val_type,
      key_bin,
      prop_rem,
      props,
      node_id,
      ops_rem,
      ops_acc
    )
  end

  defp decode_props(_bin, _prop_rem, _props, _node_id, _ops_rem, _ops_acc) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<0::8, rest::binary>>,
         @val_bool,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), false)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(
         <<1::8, rest::binary>>,
         @val_bool,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), true)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(
         <<invalid::8, _rest::binary>>,
         @val_bool,
         _key_bin,
         _prop_rem,
         _props,
         _node_id,
         _ops_rem,
         _ops_acc
       ) do
    {:error, {:invalid_boolean, invalid}}
  end

  defp decode_prop_and_continue(_rest, @val_bool, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<val::signed-64, rest::binary>>,
         @val_int64,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), val)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(_rest, @val_int64, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<val::float-64, rest::binary>>,
         @val_float64,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), val)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(
         <<_::binary-size(8), _rest::binary>>,
         @val_float64,
         _key_bin,
         _p,
         _pr,
         _n,
         _or,
         _oa
       ) do
    {:error, :invalid_float}
  end

  defp decode_prop_and_continue(_rest, @val_float64, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<len::32, bytes::binary-size(len), rest::binary>>,
         @val_binary,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), bytes)
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(_rest, @val_binary, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<len::16, utf8::binary-size(len), rest::binary>>,
         @val_atom,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    case existing_atom(utf8) do
      {:ok, atom} ->
        next_props = Map.put(props, decode_prop_key(key_bin), atom)
        continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)

      :error ->
        {:error, {:unknown_atom, utf8}}
    end
  end

  defp decode_prop_and_continue(_rest, @val_atom, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(
         <<r::8, g::8, b::8, a::8, rest::binary>>,
         @val_rgba,
         key_bin,
         prop_rem,
         props,
         node_id,
         ops_rem,
         ops_acc
       ) do
    next_props = Map.put(props, decode_prop_key(key_bin), {:rgba, r, g, b, a})
    continue_props(rest, prop_rem, next_props, node_id, ops_rem, ops_acc)
  end

  defp decode_prop_and_continue(_rest, @val_rgba, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, :truncated}
  end

  defp decode_prop_and_continue(_rest, val_type, _key_bin, _p, _pr, _n, _or, _oa) do
    {:error, {:unknown_value_type, val_type}}
  end

  @compile {:inline, continue_props: 6}
  defp continue_props(rest, 1, props, node_id, 1, ops_acc) do
    finish_decode_ops(rest, [{:update_props, node_id, props} | ops_acc])
  end

  defp continue_props(rest, 1, props, node_id, ops_rem, ops_acc) do
    decode_ops(rest, ops_rem - 1, [{:update_props, node_id, props} | ops_acc])
  end

  defp continue_props(rest, prop_rem, props, node_id, ops_rem, ops_acc) do
    decode_props(rest, prop_rem - 1, props, node_id, ops_rem, ops_acc)
  end

  # Only convert property keys that already exist in the BEAM atom table;
  # unknown keys remain binaries so untrusted input cannot exhaust atoms.
  defp decode_prop_key(key_bin) do
    :erlang.binary_to_existing_atom(key_bin, :utf8)
  rescue
    ArgumentError -> key_bin
  end

  defp existing_atom(utf8) do
    {:ok, :erlang.binary_to_existing_atom(utf8, :utf8)}
  rescue
    ArgumentError -> :error
  end
end
