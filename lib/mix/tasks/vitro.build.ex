defmodule Mix.Tasks.Vitro.Build do
  @moduledoc """
  Builds a distributable desktop bundle for a Vitro application.

  ## Usage

      mix vitro.build --target macos|linux|windows [--name NAME] [--app MODULE] [--output DIR] [--dry-run]

  ## Configuration

  Project defaults can be set under `:vitro` in `mix.exs`:

      def project do
        [
          app: :my_app,
          vitro: [
            name: "MyApp",
            app_module: MyApp,
            bundle_id: "com.example.myapp",
            target: :macos,
            output_dir: "_build/vitro_dist"
          ]
        ]
      end

  CLI flags override any values read from `Mix.Project.config()[:vitro]`.
  """

  use Mix.Task

  alias Vitro.Packager

  @shortdoc "Builds a Vitro desktop bundle (.app, .AppDir, or Windows portable)"

  @switches [
    target: :string,
    name: :string,
    app: :string,
    output: :string,
    dry_run: :boolean,
    version: :string,
    bundle_id: :string,
    icon: :string
  ]

  @aliases [
    t: :target,
    n: :name,
    a: :app,
    o: :output
  ]

  @impl Mix.Task
  def run(args) do
    {cli_opts, positional, invalid} =
      OptionParser.parse(args, strict: @switches, aliases: @aliases)

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.build: #{inspect(invalid)}")
    end

    if positional != [] do
      Mix.raise(
        "Unexpected positional arguments for mix vitro.build: #{inspect(positional)}\n" <>
          "Usage: mix vitro.build --target macos|linux|windows [--name NAME] [--app MODULE] [--output DIR] [--dry-run]"
      )
    end

    project_defaults = read_project_defaults()
    merged_opts = merge_cli_opts(project_defaults, cli_opts)

    case Packager.build(merged_opts) do
      {:ok, result} ->
        print_summary(result)
        :ok

      {:error, reason} ->
        Mix.raise("Failed to build Vitro bundle: #{format_error(reason)}")
    end
  end

  defp read_project_defaults do
    project_config = Mix.Project.config()
    vitro_cfg = Keyword.get(project_config, :vitro, [])

    base =
      cond do
        Keyword.keyword?(vitro_cfg) -> Map.new(vitro_cfg)
        is_map(vitro_cfg) -> vitro_cfg
        true -> %{}
      end

    base
    |> maybe_remap_key(:app, :app_module)
    |> maybe_remap_key(:output, :output_dir)
    |> Map.put_new(:version, Keyword.get(project_config, :version))
  end

  defp maybe_remap_key(map, from_key, to_key) do
    case Map.pop(map, from_key) do
      {nil, rest} -> rest
      {val, rest} -> Map.put_new(rest, to_key, val)
    end
  end

  defp merge_cli_opts(defaults, cli_opts) do
    defaults
    |> maybe_put_cli(:target, Keyword.get(cli_opts, :target))
    |> maybe_put_cli(:name, Keyword.get(cli_opts, :name))
    |> maybe_put_cli(:app_module, parse_module(Keyword.get(cli_opts, :app)))
    |> maybe_put_cli(:output_dir, Keyword.get(cli_opts, :output))
    |> maybe_put_cli(:dry_run, Keyword.get(cli_opts, :dry_run))
    |> maybe_put_cli(:version, Keyword.get(cli_opts, :version))
    |> maybe_put_cli(:bundle_id, Keyword.get(cli_opts, :bundle_id))
    |> maybe_put_cli(:icon, Keyword.get(cli_opts, :icon))
  end

  defp maybe_put_cli(map, _key, nil), do: map
  defp maybe_put_cli(map, key, value), do: Map.put(map, key, value)

  defp parse_module(nil), do: nil

  defp parse_module(str) when is_binary(str) do
    trimmed = String.trim(str)

    if trimmed == "" do
      ""
    else
      trimmed
      |> String.trim_leading("Elixir.")
      |> String.split(".", trim: true)
      |> Module.concat()
    end
  end

  defp print_summary(result) do
    mode_label = if result.dry_run, do: " (dry-run)", else: ""
    Mix.shell().info("Vitro build complete#{mode_label}:")
    Mix.shell().info("  Target: #{result.target}")
    Mix.shell().info("  Bundle: #{result.bundle_path}")
    Mix.shell().info("  Files (#{length(result.files)}):")

    Enum.each(result.files, fn file ->
      Mix.shell().info("    - #{file}")
    end)
  end

  defp format_error({:missing_required_field, :name}),
    do: "missing required :name (pass --name NAME or configure :vitro in mix.exs)"

  defp format_error({:missing_required_field, :app_module}),
    do: "missing required :app_module (pass --app MODULE or configure :vitro in mix.exs)"

  defp format_error({:unsupported_target, target}),
    do: "unsupported target #{inspect(target)} (expected :macos, :linux, or :windows)"

  defp format_error(reason), do: inspect(reason)
end
