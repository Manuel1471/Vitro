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

  @triple_artifacts %{
    "aarch64-apple-darwin" => ["vitro_macos_host", "vitro_macos_nif.so"],
    "x86_64-apple-darwin" => ["vitro_macos_host", "vitro_macos_nif.so"],
    "x86_64-unknown-linux-gnu" => ["vitro_linux_host", "vitro_linux_nif.so"],
    "aarch64-unknown-linux-gnu" => ["vitro_linux_host", "vitro_linux_nif.so"],
    "x86_64-pc-windows-gnu" => ["vitro_windows_host.exe", "vitro_windows_nif.dll"]
  }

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
    "#{release_base_url(opts)}/v#{clean_version}/#{filename}"
  end

  @doc """
  Returns the download URL for the release `SHA256SUMS.txt` manifest for `version`.

  Accepts the same `:base_url` and `:repo` options as `download_url/3`.
  """
  @spec checksums_url(String.t(), keyword()) :: String.t()
  def checksums_url(version, opts \\ []) when is_list(opts) do
    clean_version = normalize_version(version)
    "#{release_base_url(opts)}/v#{clean_version}/SHA256SUMS.txt"
  end

  @doc """
  Parses standard `sha256sum` manifest content (`"<64-hex>  <filename>"`) into
  a `%{filename => sha256_hex}` map with lowercase hex digests.
  """
  @spec parse_checksums(String.t()) :: %{String.t() => String.t()}
  def parse_checksums(content) when is_binary(content) do
    content
    |> String.split(~r/\r?\n/, trim: true)
    |> Enum.reduce(%{}, fn line, acc ->
      trimmed = String.trim(line)

      cond do
        trimmed == "" or String.starts_with?(trimmed, "#") ->
          acc

        match = Regex.run(~r/^([0-9a-fA-F]{64})\s+\*?(.+)$/, trimmed) ->
          [_, hex, filename] = match
          Map.put(acc, String.trim(filename), String.downcase(hex))

        true ->
          acc
      end
    end)
  end

  @doc """
  Downloads `SHA256SUMS.txt` for `version` using the configured `:downloader`
  and looks up the expected SHA-256 hex digest for the `triple` artifact.
  """
  @spec fetch_expected_sha256(String.t(), String.t(), keyword()) ::
          {:ok, String.t()} | {:error, term()}
  def fetch_expected_sha256(version, triple, opts \\ [])
      when is_binary(triple) and is_list(opts) do
    clean_version = normalize_version(version)
    filename = artifact_filename(clean_version, triple)
    url = Keyword.get_lazy(opts, :checksums_url, fn -> checksums_url(clean_version, opts) end)
    downloader = Keyword.get(opts, :downloader, &httpc_download/2)

    staging_dir =
      Path.join(System.tmp_dir!(), "vitro_checksums_#{System.unique_integer([:positive])}")

    checksums_path = Path.join(staging_dir, "SHA256SUMS.txt")

    try do
      File.mkdir_p!(staging_dir)

      with :ok <- run_downloader(downloader, url, checksums_path),
           {:ok, content} <- File.read(checksums_path) do
        content
        |> parse_checksums()
        |> lookup_checksum(filename)
      end
    after
      File.rm_rf(staging_dir)
    end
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
      # Use constant-time comparison after fixed-length hex validation.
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

  @doc """
  Returns the default `priv` directory path for `:vitro`.
  """
  @spec default_priv_dir() :: Path.t()
  def default_priv_dir do
    case :code.priv_dir(:vitro) do
      {:error, :bad_name} -> Path.expand("../../priv", __DIR__)
      dir -> List.to_string(dir)
    end
  end

  @doc """
  Returns the expected native artifact filenames for `triple`.
  """
  @spec required_artifacts(String.t()) :: [String.t()]
  def required_artifacts(triple \\ target_triple()) when is_binary(triple) do
    case Map.fetch(@triple_artifacts, triple) do
      {:ok, artifacts} ->
        artifacts

      :error ->
        raise ArgumentError, "unsupported target triple: #{inspect(triple)}"
    end
  end

  @doc """
  Checks local native artifacts in `priv_dir` without downloading anything.

  ## Options

    * `:priv_dir` - Target `priv` directory (defaults to `default_priv_dir/0`).
    * `:triple` - Target triple (defaults to `target_triple/0`).
  """
  @spec artifact_status(keyword()) :: map()
  def artifact_status(opts \\ []) when is_list(opts) do
    priv_dir = Keyword.get_lazy(opts, :priv_dir, &default_priv_dir/0)
    triple = Keyword.get_lazy(opts, :triple, &target_triple/0)
    artifacts = required_artifacts(triple)

    {present, missing} =
      Enum.split_with(artifacts, fn name ->
        File.regular?(Path.join(priv_dir, name))
      end)

    %{
      triple: triple,
      priv_dir: priv_dir,
      artifacts: artifacts,
      present: present,
      missing: missing,
      installed?: missing == []
    }
  end

  @doc """
  Returns `true` if all required native artifacts for the target triple exist in
  `priv_dir`.
  """
  @spec installed?(keyword()) :: boolean()
  def installed?(opts \\ []) when is_list(opts) do
    artifact_status(opts).installed?
  end

  @doc """
  Ensures Vitro's precompiled native artifacts are present in `priv_dir`.

  If any expected artifact is missing (or `force: true` is passed), downloads
  the release tarball using `:downloader` (defaulting to Erlang STDLIB
  `:httpc` with `:inets` and `:ssl` started), verifies SHA-256 against
  `:expected_sha256` when provided, and extracts the archive into `priv_dir`
  via `:erl_tar.extract/2`.

  ## Options

    * `:priv_dir` - Destination directory (defaults to `default_priv_dir/0`).
    * `:triple` - Target triple (defaults to `target_triple/0`).
    * `:version` - Release version string (defaults to `:vitro` app version or `"0.1.0"`).
    * `:url` - Explicit tarball URL override.
    * `:base_url` - Release base URL passed to `download_url/3`.
    * `:repo` - GitHub `"owner/repo"` passed to `download_url/3`.
    * `:expected_sha256` - Optional SHA-256 hex digest to verify before extraction.
    * `:verify_checksum` - When `true` and `:expected_sha256` is `nil`,
      automatically fetches `SHA256SUMS.txt` via `fetch_expected_sha256/3` and
      verifies the downloaded tarball before extraction (`false`).
    * `:force` - Re-download and extract even if artifacts already exist (`false`).
    * `:downloader` - Custom downloader function `(url, dest_path) -> :ok | {:ok, path} | {:error, term()}`
      or `(url) -> {:ok, binary()} | {:error, term()}`.
  """
  @spec ensure_installed(keyword()) :: {:ok, map()} | {:error, term()}
  def ensure_installed(opts \\ []) when is_list(opts) do
    priv_dir = Keyword.get_lazy(opts, :priv_dir, &default_priv_dir/0)
    triple = Keyword.get_lazy(opts, :triple, &target_triple/0)
    force? = Keyword.get(opts, :force, false)

    with {:ok, artifacts} <- fetch_required_artifacts(triple) do
      missing =
        Enum.reject(artifacts, fn name ->
          File.regular?(Path.join(priv_dir, name))
        end)

      if missing == [] and not force? do
        {:ok,
         %{
           status: :already_installed,
           triple: triple,
           priv_dir: priv_dir,
           artifacts: Enum.map(artifacts, &Path.join(priv_dir, &1))
         }}
      else
        version = normalize_version(Keyword.get_lazy(opts, :version, &default_version/0))
        url = Keyword.get_lazy(opts, :url, fn -> download_url(version, triple, opts) end)
        expected_sha256 = Keyword.get(opts, :expected_sha256)
        verify_checksum? = Keyword.get(opts, :verify_checksum, false)
        downloader = Keyword.get(opts, :downloader, &httpc_download/2)

        with {:ok, resolved_sha256} <-
               resolve_expected_sha256(expected_sha256, verify_checksum?, version, triple, opts) do
          download_and_extract(
            url,
            priv_dir,
            triple,
            version,
            artifacts,
            resolved_sha256,
            downloader
          )
        end
      end
    end
  end

  # --- Private Helpers ---

  defp release_base_url(opts) do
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
  end

  defp lookup_checksum(checksums, filename) do
    case Map.fetch(checksums, filename) do
      {:ok, sha256} ->
        {:ok, sha256}

      :error ->
        case Enum.find(checksums, fn {key, _val} -> Path.basename(key) == filename end) do
          {_key, sha256} -> {:ok, sha256}
          nil -> {:error, {:checksum_not_found, filename}}
        end
    end
  end

  defp resolve_expected_sha256(nil, true, version, triple, opts) do
    fetch_expected_sha256(version, triple, opts)
  end

  defp resolve_expected_sha256(expected_sha256, _verify_checksum?, _version, _triple, _opts) do
    {:ok, expected_sha256}
  end

  defp fetch_required_artifacts(triple) do
    case Map.fetch(@triple_artifacts, triple) do
      {:ok, artifacts} -> {:ok, artifacts}
      :error -> {:error, {:unsupported_triple, triple}}
    end
  end

  defp default_version do
    case Application.spec(:vitro, :vsn) do
      vsn when is_list(vsn) ->
        List.to_string(vsn)

      _ ->
        if Code.ensure_loaded?(Mix.Project) do
          Mix.Project.config()[:version] || "0.1.0"
        else
          "0.1.0"
        end
    end
  end

  defp download_and_extract(
         url,
         priv_dir,
         triple,
         version,
         artifacts,
         expected_sha256,
         downloader
       ) do
    staging_dir =
      Path.join(System.tmp_dir!(), "vitro_precompiled_#{System.unique_integer([:positive])}")

    tarball_path = Path.join(staging_dir, artifact_filename(version, triple))

    try do
      File.mkdir_p!(staging_dir)

      # Download into an isolated temp directory and verify SHA-256 before
      # inspecting or extracting the tarball into priv_dir.
      with :ok <- run_downloader(downloader, url, tarball_path),
           :ok <- maybe_verify_checksum(tarball_path, expected_sha256),
           :ok <- extract_tarball(tarball_path, priv_dir, staging_dir) do
        still_missing =
          Enum.reject(artifacts, fn name ->
            File.regular?(Path.join(priv_dir, name))
          end)

        if still_missing == [] do
          {:ok,
           %{
             status: :installed,
             triple: triple,
             version: version,
             url: url,
             priv_dir: priv_dir,
             artifacts: Enum.map(artifacts, &Path.join(priv_dir, &1))
           }}
        else
          {:error, {:missing_artifacts, still_missing}}
        end
      end
    after
      File.rm_rf(staging_dir)
    end
  end

  defp run_downloader(downloader, url, dest_path) when is_function(downloader, 2) do
    case downloader.(url, dest_path) do
      :ok -> ensure_downloaded_file(dest_path)
      {:ok, ^dest_path} -> ensure_downloaded_file(dest_path)
      {:ok, other_path} when is_binary(other_path) -> copy_to_dest(other_path, dest_path)
      {:error, _reason} = error -> error
      other -> {:error, {:invalid_downloader_return, other}}
    end
  end

  defp run_downloader(downloader, url, dest_path) when is_function(downloader, 1) do
    case downloader.(url) do
      {:ok, body} when is_binary(body) -> File.write(dest_path, body)
      {:error, _reason} = error -> error
      other -> {:error, {:invalid_downloader_return, other}}
    end
  end

  defp run_downloader(other, _url, _dest_path) do
    {:error, {:invalid_downloader, other}}
  end

  defp ensure_downloaded_file(path) do
    if File.regular?(path), do: :ok, else: {:error, {:download_missing_file, path}}
  end

  defp copy_to_dest(src, dest) do
    case File.cp(src, dest) do
      :ok -> :ok
      {:error, reason} -> {:error, reason}
    end
  end

  defp maybe_verify_checksum(_path, nil), do: :ok
  defp maybe_verify_checksum(_path, ""), do: :ok

  defp maybe_verify_checksum(path, expected_hex) when is_binary(expected_hex) do
    verify_checksum(path, expected_hex)
  end

  defp extract_tarball(tarball_path, priv_dir, staging_dir) do
    File.mkdir_p!(priv_dir)
    tar_opts = tar_compression_opts(tarball_path)
    tar_charlist = String.to_charlist(tarball_path)

    with {:ok, entries} <- :erl_tar.table(tar_charlist, tar_opts),
         :ok <- validate_tar_entries(entries) do
      entry_paths = Enum.map(entries, &List.to_string/1)

      if Enum.any?(entry_paths, &String.starts_with?(&1, "priv/")) do
        extract_dir = Path.join(staging_dir, "extracted")
        File.mkdir_p!(extract_dir)

        with :ok <-
               :erl_tar.extract(tar_charlist, [{:cwd, String.to_charlist(extract_dir)} | tar_opts]) do
          copy_extracted_priv_files(extract_dir, priv_dir)
        end
      else
        :erl_tar.extract(tar_charlist, [{:cwd, String.to_charlist(priv_dir)} | tar_opts])
      end
    end
  end

  defp tar_compression_opts(path) do
    # Sniff gzip magic bytes (0x1F 0x8B) rather than relying on filename extension.
    case File.open(path, [:read, :binary], fn io -> IO.binread(io, 2) end) do
      {:ok, <<0x1F, 0x8B>>} -> [:compressed]
      _ -> []
    end
  end

  defp validate_tar_entries(entries) do
    # Guard against path-traversal (Zip-Slip) entries before extracting to disk.
    bad_entry =
      Enum.find(entries, fn entry ->
        path = List.to_string(entry)
        String.starts_with?(path, "/") or ".." in Path.split(path)
      end)

    if bad_entry do
      {:error, {:unsafe_tar_entry, List.to_string(bad_entry)}}
    else
      :ok
    end
  end

  defp copy_extracted_priv_files(extract_dir, priv_dir) do
    source_root =
      if File.dir?(Path.join(extract_dir, "priv")) do
        Path.join(extract_dir, "priv")
      else
        extract_dir
      end

    case File.ls(source_root) do
      {:ok, names} ->
        Enum.reduce_while(names, :ok, fn name, :ok ->
          src = Path.join(source_root, name)
          dest = Path.join(priv_dir, name)

          if File.regular?(src) do
            with :ok <- File.cp(src, dest),
                 {:ok, %{mode: mode}} <- File.stat(src),
                 :ok <- File.chmod(dest, mode) do
              {:cont, :ok}
            else
              {:error, reason} -> {:halt, {:error, reason}}
            end
          else
            {:cont, :ok}
          end
        end)

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp httpc_download(url, dest_path) do
    with :ok <- ensure_otp_app(:inets),
         :ok <- ensure_otp_app(:ssl) do
      headers = [{~c"user-agent", ~c"vitro-precompiled"}]

      http_opts =
        [
          autoredirect: true,
          timeout: 60_000,
          connect_timeout: 15_000
        ] ++ maybe_ssl_http_opts(url)

      case apply(:httpc, :request, [
             :get,
             {String.to_charlist(url), headers},
             http_opts,
             [body_format: :binary]
           ]) do
        {:ok, {{_http_ver, status, _reason}, _resp_headers, body}}
        when status in 200..299 and is_binary(body) ->
          File.write(dest_path, body)

        {:ok, {{_http_ver, status, _reason}, _resp_headers, _body}} ->
          {:error, {:http_status, status, url}}

        {:error, reason} ->
          {:error, {:download_failed, reason}}
      end
    end
  end

  defp ensure_otp_app(app) do
    if Code.ensure_loaded?(Mix) and function_exported?(Mix, :ensure_application!, 1) do
      Mix.ensure_application!(app)
    end

    case Application.ensure_all_started(app) do
      {:ok, _started} -> :ok
      {:error, _reason} = error -> error
    end
  end

  defp maybe_ssl_http_opts("https://" <> _rest) do
    # Enforce TLS peer/hostname verification using OS CA certificates via apply/3
    # so older OTP releases without :public_key.cacerts_get/0 still compile cleanly.
    try do
      cacerts = apply(:public_key, :cacerts_get, [])
      match_fun = apply(:public_key, :pkix_verify_hostname_match_fun, [:https])

      [
        ssl: [
          verify: :verify_peer,
          cacerts: cacerts,
          depth: 4,
          customize_hostname_check: [match_fun: match_fun]
        ]
      ]
    rescue
      _ -> []
    catch
      _, _ -> []
    end
  end

  defp maybe_ssl_http_opts(_url), do: []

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
