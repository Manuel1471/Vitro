defmodule Mix.Tasks.Vitro.New do
  @moduledoc """
  Scaffolds a new Vitro Elixir desktop application.

  ## Usage

      mix vitro.new <path> [--module ModuleName] [--force]

  ## Options

    * `--module` (`-m`) - Root Elixir module name (defaults to camelized directory name).
    * `--force` - Overwrite existing generated files if present.
  """

  use Mix.Task

  @shortdoc "Creates a new Vitro application"

  @switches [
    module: :string,
    force: :boolean
  ]

  @aliases [
    m: :module
  ]

  @type generate_result :: %{
          path: String.t(),
          app: atom(),
          module: module(),
          app_module: module(),
          files: [String.t()]
        }

  @impl Mix.Task
  def run(args) do
    {opts, positional, invalid} =
      OptionParser.parse(args, strict: @switches, aliases: @aliases)

    if invalid != [] do
      Mix.raise("Invalid options for mix vitro.new: #{inspect(invalid)}")
    end

    target_path =
      case positional do
        [path] ->
          path

        _ ->
          Mix.raise(
            "Expected a project path.\nUsage: mix vitro.new <path> [--module ModuleName] [--force]"
          )
      end

    case generate(target_path, opts) do
      {:ok, result} ->
        print_summary(result)
        :ok

      {:error, reason} ->
        Mix.raise("Failed to scaffold Vitro project: #{format_error(reason)}")
    end
  end

  @doc """
  Generates a complete, ready-to-run Vitro project at `path`.

  Pure Elixir helper suitable for direct invocation from `ExUnit` tests without
  calling `Mix.raise/1` or exiting the VM.

  ## Options

    * `:module` - Root module name as a string (e.g. `"MyApp"`) or module atom.
    * `:app` - OTP application name as an atom or snake_case string.
    * `:force` - Overwrite existing files if `true` (default `false`).
  """
  @spec generate(String.t(), keyword()) :: {:ok, generate_result()} | {:error, term()}
  def generate(path, opts \\ [])

  def generate(path, opts) when is_binary(path) and is_list(opts) do
    trimmed = String.trim(path)

    if trimmed == "" do
      {:error, {:invalid_path, path}}
    else
      target_dir = Path.expand(trimmed)
      force? = Keyword.get(opts, :force, false)

      with :ok <- check_target_dir(target_dir),
           {:ok, app_str} <- resolve_app_name(target_dir, Keyword.get(opts, :app)),
           {:ok, module_name} <- resolve_module_name(app_str, Keyword.get(opts, :module)),
           templates = build_templates(app_str, module_name),
           :ok <- check_existing_files(target_dir, templates, force?),
           {:ok, written_files} <- write_templates(target_dir, templates) do
        {:ok,
         %{
           path: target_dir,
           app: String.to_atom(app_str),
           module: Module.concat([module_name]),
           app_module: Module.concat([module_name, "App"]),
           files: written_files
         }}
      end
    end
  end

  def generate(path, _opts), do: {:error, {:invalid_path, path}}

  # --- Validation & Resolution ---

  defp check_target_dir(target_dir) do
    if File.regular?(target_dir) do
      {:error, {:not_a_directory, target_dir}}
    else
      :ok
    end
  end

  defp resolve_app_name(target_dir, nil) do
    target_dir
    |> Path.basename()
    |> normalize_app_name()
  end

  defp resolve_app_name(_target_dir, app) when is_atom(app) do
    app
    |> Atom.to_string()
    |> normalize_app_name()
  end

  defp resolve_app_name(_target_dir, app) when is_binary(app) do
    normalize_app_name(app)
  end

  defp resolve_app_name(_target_dir, app), do: {:error, {:invalid_app_name, app}}

  defp normalize_app_name(raw) do
    normalized =
      raw
      |> String.trim()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_]+/, "_")
      |> String.trim("_")

    if normalized =~ ~r/^[a-z][a-z0-9_]*$/ do
      {:ok, normalized}
    else
      {:error, {:invalid_app_name, raw}}
    end
  end

  defp resolve_module_name(app_str, nil) do
    {:ok, Macro.camelize(app_str)}
  end

  defp resolve_module_name(_app_str, mod) when is_atom(mod) do
    mod
    |> Atom.to_string()
    |> validate_module_string()
  end

  defp resolve_module_name(_app_str, mod) when is_binary(mod) do
    validate_module_string(mod)
  end

  defp resolve_module_name(_app_str, mod), do: {:error, {:invalid_module_name, mod}}

  defp validate_module_string(raw) do
    cleaned =
      raw
      |> String.trim()
      |> String.trim_leading("Elixir.")

    segments = String.split(cleaned, ".", trim: false)

    if cleaned != "" and Enum.all?(segments, &(&1 =~ ~r/^[A-Z][A-Za-z0-9_]*$/)) do
      {:ok, cleaned}
    else
      {:error, {:invalid_module_name, raw}}
    end
  end

  defp check_existing_files(_target_dir, _templates, true), do: :ok

  defp check_existing_files(target_dir, templates, false) do
    existing =
      Enum.find_value(templates, fn {rel_path, _content} ->
        full_path = Path.join(target_dir, rel_path)
        if File.exists?(full_path), do: full_path
      end)

    if existing do
      {:error, {:already_exists, existing}}
    else
      :ok
    end
  end

  defp write_templates(target_dir, templates) do
    Enum.reduce_while(templates, {:ok, []}, fn {rel_path, content}, {:ok, acc} ->
      full_path = Path.join(target_dir, rel_path)

      with :ok <- File.mkdir_p(Path.dirname(full_path)),
           :ok <- File.write(full_path, content) do
        {:cont, {:ok, [full_path | acc]}}
      else
        {:error, reason} -> {:halt, {:error, {:file_write_failed, full_path, reason}}}
      end
    end)
    |> case do
      {:ok, files} -> {:ok, Enum.reverse(files)}
      error -> error
    end
  end

  # --- Project Templates ---

  defp build_templates(app_str, module_name) do
    [
      {"mix.exs", mix_exs_template(app_str, module_name)},
      {".formatter.exs", formatter_template()},
      {"lib/#{app_str}.ex", root_module_template(module_name)},
      {"lib/#{app_str}/app.ex", app_module_template(module_name)},
      {"test/test_helper.exs", test_helper_template()},
      {"test/#{app_str}_test.exs", app_test_template(module_name)},
      {"README.md", readme_template(app_str, module_name)}
    ]
  end

  defp mix_exs_template(app_str, module_name) do
    """
    defmodule #{module_name}.MixProject do
      use Mix.Project

      def project do
        [
          app: :#{app_str},
          version: "0.1.0",
          elixir: "~> 1.18",
          start_permanent: Mix.env() == :prod,
          deps: deps(),
          vitro: [
            name: "#{module_name}",
            app_module: #{module_name}.App,
            bundle_id: "dev.vitro.#{app_str}"
          ]
        ]
      end

      def application do
        [
          extra_applications: [:logger]
        ]
      end

      defp deps do
        [
          {:vitro, "~> 0.1"}
          # For local Vitro development, point to your checkout instead:
          # {:vitro, path: "../Vitro"}
        ]
      end
    end
    """
  end

  defp formatter_template do
    """
    [
      inputs: ["{mix,.formatter}.exs", "{config,lib,test}/**/*.{ex,exs}"]
    ]
    """
  end

  defp root_module_template(module_name) do
    """
    defmodule #{module_name} do
      @moduledoc \"\"\"
      #{module_name} desktop application powered by Vitro.
      \"\"\"

      @doc \"\"\"
      Returns the root `Vitro.App` module for #{module_name}.
      \"\"\"
      @spec app_module() :: module()
      def app_module, do: #{module_name}.App
    end
    """
  end

  defp app_module_template(module_name) do
    """
    defmodule #{module_name}.App do
      @moduledoc \"\"\"
      Root `Vitro.App` for #{module_name}.
      \"\"\"

      use Vitro.App

      import Vitro.UI

      alias Vitro.Theme
      alias Vitro.Widgets

      @impl true
      def init(_opts) do
        %{
          count: 0,
          theme: Theme.dark()
        }
      end

      @impl true
      def render(state) do
        theme = state.theme

        window(
          [
            key: :root_window,
            title: "#{module_name}",
            width: 720.0,
            height: 480.0,
            background_color: Theme.color(theme, :background),
            padding: Theme.space(theme, :xl)
          ],
          [
            column([key: :main_layout, gap: Theme.space(theme, :lg), flex_grow: 1.0], [
              row([key: :header, align: :center, justify: :space_between], [
                text("#{module_name}",
                  key: :app_title,
                  font_size: Theme.font_size(theme, :title),
                  font_weight: :bold,
                  color: Theme.color(theme, :text)
                ),
                Widgets.badge("Dark Mode",
                  key: :mode_badge,
                  variant: :primary,
                  theme: theme
                )
              ]),
              Widgets.divider(key: :header_divider, theme: theme),
              Widgets.card([key: :counter_card, theme: theme, gap: Theme.space(theme, :md)], [
                text("Welcome to Vitro",
                  key: :welcome_heading,
                  font_size: Theme.font_size(theme, :lg),
                  font_weight: :semibold,
                  color: Theme.color(theme, :text)
                ),
                text("Pure-Elixir native desktop UI powered by OTP.",
                  key: :welcome_subtitle,
                  font_size: Theme.font_size(theme, :md),
                  color: Theme.color(theme, :text_muted)
                ),
                text("Count: \#{state.count}",
                  key: :count_label,
                  font_size: Theme.font_size(theme, :xxl),
                  font_weight: :bold,
                  color: Theme.color(theme, :text)
                ),
                row([key: :counter_actions, gap: Theme.space(theme, :sm), align: :center], [
                  Widgets.button("Increment",
                    key: :increment_button,
                    variant: :primary,
                    on_click: :increment,
                    theme: theme
                  ),
                  Widgets.button("Decrement",
                    key: :decrement_button,
                    variant: :secondary,
                    on_click: :decrement,
                    theme: theme
                  ),
                  Widgets.button("Reset",
                    key: :reset_button,
                    variant: :ghost,
                    on_click: :reset,
                    theme: theme
                  )
                ])
              ])
            ])
          ]
        )
      end

      @impl true
      def handle_event(:increment, _event, state) do
        %{state | count: state.count + 1}
      end

      def handle_event(:decrement, _event, state) do
        %{state | count: state.count - 1}
      end

      def handle_event(:reset, _event, state) do
        %{state | count: 0}
      end

      def handle_event(_tag, _event, state), do: state
    end
    """
  end

  defp test_helper_template do
    """
    ExUnit.start()
    """
  end

  defp app_test_template(module_name) do
    """
    defmodule #{module_name}Test do
      use ExUnit.Case, async: true

      alias Vitro.Driver.Memory
      alias Vitro.Protocol.Event
      alias Vitro.Runtime

      defp find_node_id_by_prop(driver, key, value) do
        driver
        |> Memory.snapshot()
        |> Map.fetch!(:nodes)
        |> Enum.find_value(fn {id, node} ->
          if Map.get(node.props, key) == value, do: id
        end)
      end

      test "renders initial dark-mode state and updates count on click" do
        {:ok, driver} = start_supervised(Memory)

        {:ok, runtime} =
          start_supervised(
            {Runtime,
             app: #{module_name}.App,
             driver: driver,
             viewport: {720.0, 480.0},
             frame_interval_ms: 0}
          )

        assert Runtime.render_count(runtime) >= 1
        assert is_integer(find_node_id_by_prop(driver, :content, "Count: 0"))

        increment_text_id = find_node_id_by_prop(driver, :content, "Increment")
        assert is_integer(increment_text_id)
        {:ok, increment_text} = Memory.get_node(driver, increment_text_id)

        :ok =
          Memory.simulate_event(driver, %Event{
            type: :pointer_down,
            node_id: increment_text.parent,
            data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
          })

        assert Runtime.app_state(runtime).count == 1
        assert is_integer(find_node_id_by_prop(driver, :content, "Count: 1"))
      end
    end
    """
  end

  defp readme_template(app_str, module_name) do
    """
    # #{module_name}

    A native desktop application built with [Vitro](https://github.com/Manuel1471/Vitro).

    ## Getting Started

    Fetch dependencies and run the headless test suite:

    ```bash
    mix deps.get
    mix test
    ```

    ## Running Locally

    Launch the native window with live hot-reloading:

    ```bash
    mix vitro.run #{module_name}.App --hot-reload
    ```

    ## Packaging a Desktop Bundle

    Build a distributable bundle using the `:vitro` configuration in `mix.exs`:

    ```bash
    # Dry-run plan
    mix vitro.build --target macos --dry-run

    # macOS (.app), Linux (.AppDir), or Windows portable directory
    mix vitro.build --target macos --name "#{module_name}" --app #{module_name}.App
    mix vitro.build --target linux --name "#{module_name}" --app #{module_name}.App
    mix vitro.build --target windows --name "#{module_name}" --app #{module_name}.App
    ```

    Project entry points:

    - `lib/#{app_str}.ex` — top-level module (`#{module_name}`)
    - `lib/#{app_str}/app.ex` — dark-mode `Vitro.App` (`#{module_name}.App`)
    - `test/#{app_str}_test.exs` — headless `Vitro.Runtime` + `Vitro.Driver.Memory` tests
    """
  end

  # --- Output & Errors ---

  defp print_summary(result) do
    rel_dir = Path.relative_to_cwd(result.path)
    app_mod = inspect(result.app_module)

    Mix.shell().info("Created Vitro application #{inspect(result.module)} in #{result.path}:")

    Enum.each(result.files, fn file ->
      Mix.shell().info("  * #{Path.relative_to(file, result.path)}")
    end)

    Mix.shell().info("""

    Next steps:
      cd #{rel_dir}
      mix deps.get
      mix test
      mix vitro.run #{app_mod}
    """)
  end

  defp format_error({:invalid_path, path}),
    do: "invalid project path #{inspect(path)}"

  defp format_error({:not_a_directory, path}),
    do: "destination #{path} exists and is a regular file"

  defp format_error({:already_exists, path}),
    do: "file already exists at #{path} (pass --force to overwrite)"

  defp format_error({:invalid_app_name, name}),
    do:
      "invalid OTP application name #{inspect(name)} (expected lowercase alphanumeric/underscores)"

  defp format_error({:invalid_module_name, mod}),
    do: "invalid Elixir module name #{inspect(mod)}"

  defp format_error({:file_write_failed, path, reason}),
    do: "failed to write #{path}: #{inspect(reason)}"

  defp format_error(reason), do: inspect(reason)
end
