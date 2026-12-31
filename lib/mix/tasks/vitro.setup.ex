defmodule Mix.Tasks.Vitro.Setup do
  @moduledoc """
  Checks local Vitro native binaries in `priv/` or installs precompiled
  release binaries via `Vitro.Precompiled.ensure_installed/1`.

  ## Usage

      mix vitro.setup [--version X.Y.Z] [--force] [--check] [--build-fallback]

  ## Options

    * `--version` - Release version to download (defaults to project version).
    * `--force` - Re-download and overwrite existing native binaries.
    * `--check` - Inspect local `priv/` binaries and print status without
      downloading or compiling.
    * `--build-fallback` - Fall back to `mix vitro.compile_native` if
      precompiled download fails.
    * `--sha256` - Optional expected SHA-256 hex digest to verify tarball.
    * `--verify-checksums` / `--no-verify-checksums` - Automatically fetch and
      verify `SHA256SUMS.txt` when `--sha256` is omitted (defaults to `true`).
    * `--base-url` - Optional release base URL override.
    * `--repo` - Optional GitHub `"owner/repo"` override.
    * `--priv-dir` - Optional target `priv` directory override.
  """

  use Mix.Task

  alias Vitro.Precompiled

  @shortdoc "Checks or installs Vitro precompiled native binaries"

  @switches [
    version: :string,
    force: :boolean,
    check: :boolean,
    build_fallback: :boolean,
    sha256: :string,
    verify_checksums: :boolean,
    base_url: :string,
    repo: :string,
    priv_dir: :string
  ]

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} = OptionParser.parse(args, strict: @switches)

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.setup: #{inspect(invalid)}")
    end

    if positional != [] do
      Mix.raise(
        "Unexpected positional arguments for mix vitro.setup: #{inspect(positional)}\n" <>
          "Usage: mix vitro.setup [--version X.Y.Z] [--force] [--check] [--build-fallback]"
      )
    end

    if Keyword.get(opts, :check, false) do
      status = Precompiled.artifact_status(build_status_opts(opts))
      print_check_status(status)
      :ok
    else
      ensure_opts = build_ensure_opts(opts)

      case Precompiled.ensure_installed(ensure_opts) do
        {:ok, %{status: :already_installed} = info} ->
          Mix.shell().info(
            "Vitro native binaries already installed (#{info.triple}) in #{info.priv_dir}"
          )

          :ok

        {:ok, %{status: :installed} = info} ->
          Mix.shell().info(
            "Installed Vitro precompiled binaries v#{info.version} (#{info.triple}) into #{info.priv_dir}"
          )

          :ok

        {:error, reason} ->
          if Keyword.get(opts, :build_fallback, false) do
            Mix.shell().info(
              "Precompiled download unavailable (#{format_error(reason)}); falling back to mix vitro.compile_native..."
            )

            Mix.Task.run("vitro.compile_native", [])
            :ok
          else
            Mix.raise("Failed to set up Vitro native binaries: #{format_error(reason)}")
          end
      end
    end
  end

  defp build_status_opts(opts) do
    []
    |> maybe_put(:priv_dir, Keyword.get(opts, :priv_dir))
  end

  defp build_ensure_opts(opts) do
    version = Keyword.get(opts, :version) || project_version()
    expected_sha256 = Keyword.get(opts, :sha256)
    verify_checksums? = Keyword.get(opts, :verify_checksums, true)

    [version: version]
    |> maybe_put(:force, Keyword.get(opts, :force))
    |> maybe_put(:expected_sha256, expected_sha256)
    |> maybe_put(:verify_checksum, is_nil(expected_sha256) and verify_checksums?)
    |> maybe_put(:base_url, Keyword.get(opts, :base_url))
    |> maybe_put(:repo, Keyword.get(opts, :repo))
    |> maybe_put(:priv_dir, Keyword.get(opts, :priv_dir))
  end

  defp project_version do
    Mix.Project.config()[:version] || "0.1.0"
  end

  defp maybe_put(opts, _key, nil), do: opts
  defp maybe_put(opts, key, val), do: Keyword.put(opts, key, val)

  defp print_check_status(status) do
    Mix.shell().info("Vitro Native Binaries Check:")
    Mix.shell().info("  Target triple: #{status.triple}")
    Mix.shell().info("  priv_dir: #{status.priv_dir}")

    Enum.each(status.artifacts, fn artifact ->
      state_label = if artifact in status.present, do: "present", else: "missing"
      Mix.shell().info("  - #{artifact}: #{state_label}")
    end)

    overall = if status.installed?, do: "ready", else: "missing"
    Mix.shell().info("  status: #{overall}")
  end

  defp format_error(:checksum_mismatch),
    do: "SHA-256 checksum mismatch on downloaded release tarball"

  defp format_error({:checksum_not_found, filename}),
    do: "SHA-256 checksum for #{filename} not found in SHA256SUMS.txt"

  defp format_error({:http_status, status, url}),
    do: "HTTP #{status} fetching #{url}"

  defp format_error({:download_failed, reason}),
    do: "download failed: #{inspect(reason)}"

  defp format_error({:unsupported_triple, triple}),
    do: "unsupported target triple #{inspect(triple)}"

  defp format_error({:missing_artifacts, missing}),
    do: "extracted archive missing expected native artifacts: #{Enum.join(missing, ", ")}"

  defp format_error(reason), do: inspect(reason)
end
