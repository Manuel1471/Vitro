defmodule Vitro.Driver.MacOS.NIF do
  @moduledoc """
  Erlang NIF bridge to Vitro's native C protocol validator and macOS CoreText
  text measurer (`priv/vitro_macos_nif.so`).

  Implements `Vitro.TextMetrics.Measurer` so `Vitro.TextMetrics.Cache` and
  `Vitro.Driver.MacOS` can measure text batches directly via CoreText.

  Loading is resilient at compile time: if `priv/vitro_macos_nif.so` has not
  been built yet, `@on_load` returns `:ok` and `loaded?/0` reports `false`
  until `mix vitro.compile_native` is run and `load_nif/0` is called.
  """

  require Logger

  @behaviour Vitro.TextMetrics.Measurer

  alias Vitro.TextMetrics.Query
  alias Vitro.TextMetrics.Result

  @on_load :load_nif

  @font_weights %{
    regular: 0,
    bold: 1,
    medium: 2,
    light: 3,
    semibold: 4
  }

  @doc """
  Loads the native `vitro_macos_nif` shared library if present on disk.

  Returns `:ok` even when the shared library has not been compiled yet so
  Elixir compilation succeeds prior to running `mix vitro.compile_native`.
  """
  @spec load_nif() :: :ok
  def load_nif do
    path = nif_path()

    if File.exists?(path <> ".so") do
      case :erlang.load_nif(String.to_charlist(path), 0) do
        :ok ->
          :ok

        {:error, {:reload, _}} ->
          :ok

        {:error, reason} ->
          Logger.warning("Failed to load Vitro macOS NIF at #{path}: #{inspect(reason)}")
          :ok
      end
    else
      :ok
    end
  end

  @doc """
  Returns `true` if the native NIF library is currently loaded into the BEAM.
  """
  @spec loaded?() :: boolean()
  def loaded? do
    is_integer(abi_version())
  rescue
    ErlangError -> false
  end

  @doc """
  Returns the compiled C ABI version (`VITRO_ABI_VERSION`).
  """
  @spec abi_version() :: pos_integer()
  def abi_version do
    :erlang.nif_error(:nif_not_loaded)
  end

  @doc """
  Validates an encoded `Vitro.Protocol` v1 binary batch using the C protocol decoder.
  """
  @spec validate_batch(binary()) :: :ok | {:error, integer()}
  def validate_batch(_batch) do
    :erlang.nif_error(:nif_not_loaded)
  end

  @doc """
  Measures a list of raw CoreText NIF query tuples:

      {text, font_family, font_size, font_weight_int, max_width_or_neg1, line_height}

  Returns `{:ok, [{width, height, baseline, line_count}, ...]}` or `{:error, reason}`.
  """
  @spec measure_text_batch([
          {binary(), binary(), float(), non_neg_integer(), float(), float()}
        ]) ::
          {:ok, [{float(), float(), float(), pos_integer()}]} | {:error, term()}
  def measure_text_batch(_queries) do
    :erlang.nif_error(:nif_not_loaded)
  end

  @doc """
  Invokes a registered native C plugin handler via `vitro_plugin_invoke`.

  Returns `{:ok, out_bin}` on success, `{:error, rc}` when the native C
  plugin returns a non-zero status code, or `{:error, :nif_not_loaded}` when
  the NIF library is not loaded.
  """
  @spec invoke_plugin(String.t(), String.t(), binary()) ::
          {:ok, binary()} | {:error, integer() | :nif_not_loaded}
  def invoke_plugin(_plugin, _method, _args_bin \\ <<>>) do
    :erlang.nif_error(:nif_not_loaded)
  rescue
    ErlangError -> {:error, :nif_not_loaded}
  end

  @impl Vitro.TextMetrics.Measurer
  @spec measure_batch([Query.t()]) :: [Result.t()]
  def measure_batch([]), do: []

  def measure_batch(queries) when is_list(queries) do
    nif_queries = Enum.map(queries, &to_nif_query/1)

    case measure_text_batch(nif_queries) do
      {:ok, raw_results} ->
        Enum.map(raw_results, &to_result/1)

      {:error, reason} ->
        raise RuntimeError, "CoreText measure_text_batch failed: #{inspect(reason)}"
    end
  end

  defp to_nif_query(%Query{} = query) do
    {
      to_string(query.text),
      to_string(query.font_family),
      query.font_size * 1.0,
      Map.get(@font_weights, query.font_weight, 0),
      normalize_max_width(query.max_width),
      query.line_height * 1.0
    }
  end

  defp normalize_max_width(:infinity), do: -1.0
  defp normalize_max_width(width) when is_number(width), do: width * 1.0

  defp to_result({width, height, baseline, line_count}) do
    %Result{
      width: width * 1.0,
      height: height * 1.0,
      baseline: baseline * 1.0,
      line_count: max(1, line_count)
    }
  end

  defp nif_path do
    priv_candidate =
      case :code.priv_dir(:vitro) do
        {:error, :bad_name} -> Path.expand("../../../../priv", __DIR__)
        dir -> List.to_string(dir)
      end

    primary = Path.join(priv_candidate, "vitro_macos_nif")

    if File.exists?(primary <> ".so") do
      primary
    else
      fallback = Path.expand("../../../../priv/vitro_macos_nif", __DIR__)
      if File.exists?(fallback <> ".so"), do: fallback, else: primary
    end
  end
end
