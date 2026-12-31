defmodule Vitro.Precompiled do
  @moduledoc """
  Precompiled native artifact resolver and SHA-256 integrity verifier for Vitro.

  Enables zero-compiler-friction Hex installs by mapping host OS and CPU
  architectures to standard release triples, resolving artifact URLs, and
  verifying/generating SHA-256 checksums using built-in `:crypto`.
  """

  @default_base_url "https://github.com/Manuel1471/Vitro/releases/download"
  @chunk_bytes 65_536

  @supported_triples [
    "aarch64-apple-darwin",
    "x86_64-apple-darwin",
    "x86_64-unknown-linux-gnu",
    "aarch64-unknown-linux-gnu",
    "x86_64-pc-windows-gnu"
  ]

  @doc """
  Returns the list of supported precompiled native target triples.
  """
  @spec supported_triples() :: [String.t()]
  def supported_triples, do: @supported_triples

  @doc """
  Detects the target triple for the running host via `:os.type/0` and
  `:erlang.system_info(:system_architecture)`.
  """
  @spec target_triple() :: String.t()
  def target_triple do
    target_triple(:os.type(), :erlang.system_info(:system_architecture))
  end

  @doc """
  Resolves a standard precompiled target triple for `os` and `arch`.

  Accepts Erlang `:os.type/0` tuples (`{:unix, :darwin}`, `{:unix, :linux}`,
  `{:win32, :nt}`), atoms (`:macos`, `:linux`, `:windows`), or strings, along
  with architecture strings, charlists, or atoms (`"aarch64"`, `"arm64"`,
  `"x86_64"`, `"amd64"`, or full `:erlang.system_info(:system_architecture)`
  values such as `~c"aarch64-apple-darwin25.0.0"`).

  Raises `ArgumentError` for unsupported `{os, arch}` combinations.
  """
  @spec target_triple(term(), term()) :: String.t()
  def target_triple(os, arch) do
    case {normalize_os(os), normalize_arch(arch)} do
      {:macos, :aarch64} ->
        "aarch64-apple-darwin"

      {:macos, :x86_64} ->
        "x86_64-apple-darwin"

      {:linux, :x86_64} ->
        "x86_64-unknown-linux-gnu"

      {:linux, :aarch64} ->
        "aarch64-unknown-linux-gnu"

      {:windows, :x86_64} ->
        "x86_64-pc-windows-gnu"

      {:windows, :win32} ->
        "x86_64-pc-windows-gnu"

      _other ->
        raise ArgumentError,
              "unsupported target triple for os=#{inspect(os)} arch=#{inspect(arch)}"
    end
  end

  @doc """
  Returns the precompiled native tarball filename for `version` and `triple`.

  ## Examples

      iex> Vitro.Precompiled.artifact_filename("0.1.0", "aarch64-apple-darwin")
      "vitro-native-v0.1.0-aarch64-apple-darwin.tar.gz"
  """
  @spec artifact_filename(String.t(), String.t()) :: String.t()
  def artifact_filename(version, triple) when is_binary(triple) do
    clean_version = normalize_version(version)
    "vitro-native-v#{clean_version}-#{triple}.tar.gz"
  end

  @doc """
  Returns the download URL for the precompiled tarball matching `version` and
  `triple`.

  ## Options

    * `:base_url` - Release base URL (defaults to
      `"#{@default_base_url}"`).
    * `:repo` - GitHub `"owner/repo"` shorthand used when `:base_url` is not set.
  """
  @spec download_url(String.t(), String.t(), keyword()) :: String.t()
  def download_url(version, triple, opts \\ []) when is_binary(triple) and is_list(opts) do
    clean_version = normalize_version(version)
    filename = artifact_filename(clean_version, triple)

    base_url =
      case Keyword.get(opts, :base_url) do
        url when is_binary(url) and url != "" ->
          String.trim_trailing(url, "/")

        _ ->
          case Keyword.get(opts, :repo) do
            repo when is_binary(repo) and repo != "" ->
              "https://github.com/#{String.trim(repo, "/")}/releases/download"

            _ ->
              @default_base_url
          end
      end

    "#{base_url}/v#{clean_version}/#{filename}"
  end

  @doc """
  Computes the lowercase hexadecimal SHA-256 digest of the file at `path` using
  `:crypto`.
  """
  @spec sha256_file(Path.t()) :: {:ok, String.t()} | {:error, term()}
  def sha256_file(path) when is_binary(path) do
    case :file.open(path, [:read, :binary, :raw]) do
      {:ok, io_device} ->
        try do
          hash_stream(io_device, :crypto.hash_init(:sha256))
        after
          :file.close(io_device)
        end

      {:error, _reason} = error ->
        error
    end
  end

  @doc """
  Verifies that the SHA-256 digest of `path` matches `expected_hex`
  (case-insensitive).
  """
  @spec verify_checksum(Path.t(), String.t()) :: :ok | {:error, :checksum_mismatch | term()}
  def verify_checksum(path, expected_hex) when is_binary(path) and is_binary(expected_hex) do
    normalized_expected = expected_hex |> String.trim() |> String.downcase()

    with {:ok, actual_hex} <- sha256_file(path) do
      if byte_size(normalized_expected) == 64 and
           :crypto.hash_equals(actual_hex, normalized_expected) do
        :ok
      else
        {:error, :checksum_mismatch}
      end
    end
  end

  @doc """
  Generates a `sha256sum`-compatible manifest string (`"<hex>  <filename>\\n"`)
  for the given list of file `paths`.
  """
  @spec generate_checksums([Path.t()]) :: String.t()
  def generate_checksums(paths) when is_list(paths) do
    paths
    |> Enum.map(fn path ->
      case sha256_file(path) do
        {:ok, hex} ->
          "#{hex}  #{Path.basename(path)}\n"

        {:error, reason} ->
          raise File.Error,
            reason: reason,
            action: "compute SHA-256 checksum for",
            path: path
      end
    end)
    |> IO.iodata_to_binary()
  end

  # --- Private Helpers ---

  defp hash_stream(io_device, ctx) do
    case :file.read(io_device, @chunk_bytes) do
      {:ok, data} ->
        hash_stream(io_device, :crypto.hash_update(ctx, data))

      :eof ->
        digest = :crypto.hash_final(ctx)
        {:ok, Base.encode16(digest, case: :lower)}

      {:error, _reason} = error ->
        error
    end
  end

  defp normalize_version(version) do
    version
    |> to_string()
    |> String.trim()
    |> String.trim_leading("v")
  end

  defp normalize_os({:unix, :darwin}), do: :macos
  defp normalize_os({:unix, :linux}), do: :linux
  defp normalize_os({:win32, _}), do: :windows
  defp normalize_os(os) when os in [:macos, :darwin], do: :macos
  defp normalize_os(:linux), do: :linux
  defp normalize_os(os) when os in [:windows, :win32], do: :windows

  defp normalize_os(os) when is_binary(os) do
    case String.downcase(String.trim(os)) do
      val when val in ["macos", "darwin"] -> :macos
      "linux" -> :linux
      val when val in ["windows", "win32"] -> :windows
      _ -> :unsupported
    end
  end

  defp normalize_os(_), do: :unsupported

  defp normalize_arch(arch) when is_list(arch) do
    arch |> List.to_string() |> normalize_arch()
  end

  defp normalize_arch(arch) when is_atom(arch) do
    arch |> Atom.to_string() |> normalize_arch()
  end

  defp normalize_arch(arch) when is_binary(arch) do
    normalized = arch |> String.trim() |> String.downcase()

    cond do
      normalized in ["aarch64", "arm64"] or
          String.starts_with?(normalized, ["aarch64-", "arm64-"]) ->
        :aarch64

      normalized in ["x86_64", "amd64", "x64"] or
          String.starts_with?(normalized, ["x86_64-", "amd64-"]) ->
        :x86_64

      normalized == "win32" or String.starts_with?(normalized, "win32-") ->
        :win32

      true ->
        :unsupported
    end
  end

  defp normalize_arch(_), do: :unsupported
end
