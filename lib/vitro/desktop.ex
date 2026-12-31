defmodule Vitro.Desktop do
  @moduledoc """
  Pure-Elixir desktop integration specs and abstractions for Vitro.

  Includes keyboard shortcut matching with wire-protocol modifier bitmasks,
  declarative native menu bar/context menu builders, file dialog and alert
  specifications, and pluggable `Vitro.Desktop.Clipboard`,
  `Vitro.Desktop.Dialogs`, and `Vitro.Desktop.Notifications` abstractions.
  """

  import Bitwise

  @mod_shift 0x01
  @mod_ctrl 0x02
  @mod_alt 0x04
  @mod_meta 0x08

  @typedoc "Supported modifier key atom."
  @type modifier :: :shift | :ctrl | :alt | :meta | :super | :cmd

  @typedoc "Keyboard shortcut binding."
  @type shortcut :: %{
          key_code: non_neg_integer(),
          modifiers: non_neg_integer(),
          action: term()
        }

  defmodule Clipboard do
    @moduledoc """
    Behaviour and implementations for desktop clipboard access.
    """

    @callback read(server :: term()) :: {:ok, String.t()} | {:error, term()}
    @callback write(server :: term(), text :: String.t()) :: :ok | {:error, term()}

    defmodule Memory do
      @moduledoc """
      In-memory `Vitro.Desktop.Clipboard` server for deterministic testing.
      """

      use GenServer

      @behaviour Vitro.Desktop.Clipboard

      @doc """
      Starts an in-memory clipboard GenServer.

      Accepts `:name` and `:initial` (default `""`).
      """
      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts \\ []) when is_list(opts) do
        {gen_opts, init_opts} =
          case Keyword.pop(opts, :name) do
            {nil, rest} -> {[], rest}
            {name, rest} -> {[name: name], rest}
          end

        GenServer.start_link(__MODULE__, Keyword.get(init_opts, :initial, ""), gen_opts)
      end

      @impl Vitro.Desktop.Clipboard
      @spec read(GenServer.server()) :: {:ok, String.t()} | {:error, term()}
      def read(server) do
        GenServer.call(server, :read)
      end

      @impl Vitro.Desktop.Clipboard
      @spec write(GenServer.server(), String.t()) :: :ok | {:error, term()}
      def write(server, text) when is_binary(text) do
        GenServer.call(server, {:write, text})
      end

      @impl GenServer
      def init(initial) when is_binary(initial), do: {:ok, initial}

      @impl GenServer
      def handle_call(:read, _from, content), do: {:reply, {:ok, content}, content}

      def handle_call({:write, text}, _from, _content), do: {:reply, :ok, text}
    end

    defmodule MacOS do
      @moduledoc """
      macOS `Vitro.Desktop.Clipboard` implementation backed by `pbcopy` and `pbpaste`.
      """

      @behaviour Vitro.Desktop.Clipboard

      @impl Vitro.Desktop.Clipboard
      @spec read(term()) :: {:ok, String.t()} | {:error, term()}
      def read(_server \\ __MODULE__) do
        with :ok <- Vitro.Desktop.__ensure_macos__(),
             pbpaste when is_binary(pbpaste) <- System.find_executable("pbpaste") do
          case System.cmd(pbpaste, []) do
            {output, 0} -> {:ok, output}
            {err, code} -> {:error, {:pbpaste_failed, code, err}}
          end
        else
          nil -> {:error, :pbpaste_not_found}
          {:error, _} = err -> err
        end
      end

      @impl Vitro.Desktop.Clipboard
      @spec write(term(), String.t()) :: :ok | {:error, term()}
      def write(_server \\ __MODULE__, text) when is_binary(text) do
        with :ok <- Vitro.Desktop.__ensure_macos__(),
             :ok <- Vitro.Desktop.__check_no_nul__(text),
             pbcopy when is_binary(pbcopy) <- System.find_executable("pbcopy"),
             sh when is_binary(sh) <- System.find_executable("sh") do
          # Pass text as positional arg $1 to avoid any shell interpolation.
          case System.cmd(sh, ["-c", ~S(printf '%s' "$1" | "$2"), "_", text, pbcopy]) do
            {_out, 0} -> :ok
            {err, code} -> {:error, {:pbcopy_failed, code, err}}
          end
        else
          nil -> {:error, :pbcopy_not_found}
          {:error, _} = err -> err
        end
      end
    end
  end

  defmodule Dialogs do
    @moduledoc """
    Behaviour and implementations for native desktop file dialogs and alerts.
    """

    @type dialog_opts :: keyword() | map()
    @type open_result :: {:ok, String.t() | [String.t()]} | :cancel | {:error, term()}
    @type save_result :: {:ok, String.t()} | :cancel | {:error, term()}
    @type alert_result :: {:ok, String.t()} | :cancel | {:error, term()}

    @callback open_file(server :: term(), opts :: dialog_opts()) :: open_result()
    @callback save_file(server :: term(), opts :: dialog_opts()) :: save_result()
    @callback alert(server :: term(), opts :: dialog_opts() | String.t()) :: alert_result()

    defmodule Memory do
      @moduledoc """
      Configurable in-memory `Vitro.Desktop.Dialogs` GenServer for deterministic testing.
      """

      use GenServer

      @behaviour Vitro.Desktop.Dialogs

      @type dialog_kind :: :open_file | :save_file | :alert
      @type configured_response :: term() | (map() -> term())

      @doc """
      Starts an in-memory dialogs GenServer.

      Accepts `:name`, `:responses`, or per-kind response/queue options
      (`:open_file`, `:save_file`, `:alert`).
      """
      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts \\ []) when is_list(opts) do
        {gen_opts, init_opts} =
          case Keyword.pop(opts, :name) do
            {nil, rest} -> {[], rest}
            {name, rest} -> {[name: name], rest}
          end

        GenServer.start_link(__MODULE__, init_opts, gen_opts)
      end

      @doc """
      Configures a persistent response (or 1-arity callback) for `kind`.
      """
      @spec set_response(GenServer.server(), dialog_kind(), configured_response()) :: :ok
      def set_response(server, kind, response) when kind in [:open_file, :save_file, :alert] do
        GenServer.call(server, {:set_response, kind, response})
      end

      @doc """
      Enqueues a one-shot response for `kind` onto its FIFO queue.
      """
      @spec push_response(GenServer.server(), dialog_kind(), configured_response()) :: :ok
      def push_response(server, kind, response) when kind in [:open_file, :save_file, :alert] do
        GenServer.call(server, {:push_response, kind, response})
      end

      @doc """
      Returns the recorded dialog invocation history as `[{kind, normalized_opts}]`.
      """
      @spec history(GenServer.server()) :: [{dialog_kind(), map()}]
      def history(server) do
        GenServer.call(server, :history)
      end

      @doc """
      Clears the recorded dialog invocation history.
      """
      @spec clear_history(GenServer.server()) :: :ok
      def clear_history(server) do
        GenServer.call(server, :clear_history)
      end

      @impl Vitro.Desktop.Dialogs
      @spec open_file(GenServer.server(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(server, opts \\ []) when is_list(opts) or is_map(opts) do
        GenServer.call(server, {:invoke, :open_file, normalize_opts(opts)})
      end

      @impl Vitro.Desktop.Dialogs
      @spec save_file(GenServer.server(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(server, opts \\ []) when is_list(opts) or is_map(opts) do
        GenServer.call(server, {:invoke, :save_file, normalize_opts(opts)})
      end

      @impl Vitro.Desktop.Dialogs
      @spec alert(GenServer.server(), Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(server, opts \\ [])

      def alert(server, title) when is_binary(title) do
        alert(server, %{title: title})
      end

      def alert(server, opts) when is_list(opts) or is_map(opts) do
        GenServer.call(server, {:invoke, :alert, normalize_opts(opts)})
      end

      @doc """
      Records an alert invocation with explicit `title` and `opts`, returning the
      configured mock response.
      """
      @spec alert(GenServer.server(), String.t(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(server, title, opts)
          when is_binary(title) and (is_list(opts) or is_map(opts)) do
        merged = opts |> normalize_opts() |> Map.put(:title, title)
        GenServer.call(server, {:invoke, :alert, merged})
      end

      @impl GenServer
      def init(opts) do
        base_responses = opts |> Keyword.get(:responses, %{}) |> Map.new()

        {responses, queues} =
          Enum.reduce([:open_file, :save_file, :alert], {%{}, %{}}, fn kind, {resp_acc, q_acc} ->
            val = Keyword.get(opts, kind, Map.get(base_responses, kind))

            case val do
              list when is_list(list) ->
                {resp_acc, Map.put(q_acc, kind, list)}

              nil ->
                {resp_acc, q_acc}

              single ->
                {Map.put(resp_acc, kind, single), q_acc}
            end
          end)

        {:ok, %{responses: responses, queues: queues, history: []}}
      end

      @impl GenServer
      def handle_call({:set_response, kind, response}, _from, state) do
        {:reply, :ok, %{state | responses: Map.put(state.responses, kind, response)}}
      end

      def handle_call({:push_response, kind, response}, _from, state) do
        queues = Map.update(state.queues, kind, [response], &(&1 ++ [response]))
        {:reply, :ok, %{state | queues: queues}}
      end

      def handle_call(:history, _from, state) do
        {:reply, Enum.reverse(state.history), state}
      end

      def handle_call(:clear_history, _from, state) do
        {:reply, :ok, %{state | history: []}}
      end

      def handle_call({:invoke, kind, opts_map}, _from, state) do
        {reply, next_queues} =
          case Map.get(state.queues, kind, []) do
            [head | rest] ->
              {resolve_response(head, kind, opts_map), Map.put(state.queues, kind, rest)}

            [] ->
              configured = Map.get(state.responses, kind)
              {resolve_response(configured, kind, opts_map), state.queues}
          end

        next_state = %{
          state
          | queues: next_queues,
            history: [{kind, opts_map} | state.history]
        }

        {:reply, reply, next_state}
      end

      defp resolve_response(nil, :alert, opts_map) do
        buttons = Map.get(opts_map, :buttons, ["OK"])
        {:ok, List.first(buttons) || "OK"}
      end

      defp resolve_response(nil, _kind, _opts_map), do: :cancel

      defp resolve_response(fun, _kind, opts_map) when is_function(fun, 1) do
        fun.(opts_map)
      end

      defp resolve_response(value, _kind, _opts_map), do: value

      defp normalize_opts(opts) when is_list(opts), do: Map.new(opts)
      defp normalize_opts(opts) when is_map(opts), do: opts
    end

    defmodule MacOS do
      @moduledoc """
      macOS `Vitro.Desktop.Dialogs` implementation backed by the native Cocoa
      helper (`priv/vitro_macos_dialogs`) when available, falling back to
      `osascript` (`choose file`, `choose file name`, and `display alert`).
      """

      @behaviour Vitro.Desktop.Dialogs

      @doc """
      Returns the path to `priv/vitro_macos_dialogs` if built, or `nil`.
      """
      @spec native_helper_path() :: String.t() | nil
      def native_helper_path do
        priv_candidate =
          case :code.priv_dir(:vitro) do
            {:error, :bad_name} -> Path.expand("../../priv", __DIR__)
            dir -> List.to_string(dir)
          end

        primary = Path.join(priv_candidate, "vitro_macos_dialogs")

        if File.regular?(primary) do
          primary
        else
          fallback = Path.expand("../../priv/vitro_macos_dialogs", __DIR__)
          if File.regular?(fallback), do: fallback, else: nil
        end
      end

      @doc """
      Opens a native macOS file (or directory) chooser dialog.
      """
      @spec open_file() :: Vitro.Desktop.Dialogs.open_result()
      def open_file, do: open_file(__MODULE__, [])

      @doc """
      Opens a native macOS file (or directory) chooser dialog with `opts` (or
      against `server`).
      """
      @spec open_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(opts) when is_list(opts) or is_map(opts), do: open_file(__MODULE__, opts)
      def open_file(server), do: open_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @spec open_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)
        multiple? = Map.get(opts_map, :multiple, false) == true

        with :ok <- Vitro.Desktop.__ensure_macos__(),
             {:ok, output} <- run_open_dialog(opts_map) do
          if multiple? do
            paths = String.split(output, ["\r\n", "\n", "\r"], trim: true)
            {:ok, paths}
          else
            {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
          end
        end
      end

      @doc """
      Opens a native macOS save-file dialog.
      """
      @spec save_file() :: Vitro.Desktop.Dialogs.save_result()
      def save_file, do: save_file(__MODULE__, [])

      @doc """
      Opens a native macOS save-file dialog with `opts` (or against `server`).
      """
      @spec save_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(opts) when is_list(opts) or is_map(opts), do: save_file(__MODULE__, opts)
      def save_file(server), do: save_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @spec save_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)

        with :ok <- Vitro.Desktop.__ensure_macos__(),
             {:ok, output} <- run_save_dialog(opts_map) do
          {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
        end
      end

      @doc """
      Displays a native macOS alert dialog.
      """
      @spec alert(term() | Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title) when is_binary(title), do: alert(__MODULE__, %{title: title})
      def alert(opts) when is_list(opts) or is_map(opts), do: alert(__MODULE__, opts)
      def alert(server), do: alert(server, [])

      @impl Vitro.Desktop.Dialogs
      @spec alert(term(), Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title, opts) when is_binary(title) and (is_list(opts) or is_map(opts)) do
        alert(__MODULE__, opts |> normalize_opts() |> Map.put(:title, title))
      end

      def alert(server, title) when is_binary(title), do: alert(server, %{title: title})

      def alert(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)

        with :ok <- Vitro.Desktop.__ensure_macos__(),
             {:ok, output} <- run_alert_dialog(opts_map) do
          {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
        end
      end

      @doc """
      Displays a native macOS alert dialog with explicit `title` and `opts`.
      """
      @spec alert(term(), String.t(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(server, title, opts)
          when is_binary(title) and (is_list(opts) or is_map(opts)) do
        alert(server, opts |> normalize_opts() |> Map.put(:title, title))
      end

      @doc """
      Builds the escaped AppleScript source for `open_file/2`.
      """
      @spec build_open_file_script(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, String.t()} | {:error, term()}
      def build_open_file_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)
        directories? = Map.get(opts_map, :directories, false) == true
        multiple? = Map.get(opts_map, :multiple, false) == true
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        filters = if directories?, do: [], else: Map.get(opts_map, :filters, [])

        with :ok <- validate_optional_string(title),
             :ok <- validate_optional_string(default_path),
             :ok <- validate_string_list(filters) do
          verb = if directories?, do: "choose folder", else: "choose file"

          clauses =
            [verb]
            |> maybe_append_clause(title, &"with prompt #{applescript_string(&1)}")
            |> maybe_append_clause(
              default_path,
              &"default location POSIX file #{applescript_string(&1)}"
            )
            |> maybe_append_filters(filters)
            |> maybe_append_flag(multiple?, "with multiple selections allowed")

          expr = Enum.join(clauses, " ")

          script =
            if multiple? do
              """
              set chosenItems to #{expr}
              set outPaths to {}
              repeat with anItem in chosenItems
                set end of outPaths to POSIX path of anItem
              end repeat
              set AppleScript's text item delimiters to linefeed
              return outPaths as text
              """
              |> String.trim()
            else
              "POSIX path of (#{expr})"
            end

          {:ok, script}
        end
      end

      @doc """
      Builds the escaped AppleScript source for `save_file/2`.
      """
      @spec build_save_file_script(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, String.t()} | {:error, term()}
      def build_save_file_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        default_name = Map.get(opts_map, :default_name)

        with :ok <- validate_optional_string(title),
             :ok <- validate_optional_string(default_path),
             :ok <- validate_optional_string(default_name) do
          clauses =
            ["choose file name"]
            |> maybe_append_clause(title, &"with prompt #{applescript_string(&1)}")
            |> maybe_append_clause(
              default_path,
              &"default location POSIX file #{applescript_string(&1)}"
            )
            |> maybe_append_clause(default_name, &"default name #{applescript_string(&1)}")

          {:ok, "POSIX path of (#{Enum.join(clauses, " ")})"}
        end
      end

      @doc """
      Builds the escaped AppleScript source for `alert/2`.
      """
      @spec build_alert_script(Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              {:ok, String.t()} | {:error, term()}
      def build_alert_script(title) when is_binary(title) do
        build_alert_script(%{title: title})
      end

      def build_alert_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = normalize_opts(opts)
        title = Map.get(opts_map, :title, "Alert")
        message = Map.get(opts_map, :message, "")
        kind = Map.get(opts_map, :kind, :info)
        buttons = Map.get(opts_map, :buttons, ["OK"])

        with :ok <- validate_string(title),
             :ok <- validate_optional_string(message),
             :ok <- validate_string_list(buttons) do
          alert_type =
            case kind do
              :warning -> "warning"
              :error -> "critical"
              :critical -> "critical"
              _ -> "informational"
            end

          buttons_list =
            case buttons do
              [] -> ["OK"]
              list -> Enum.take(list, 3)
            end

          buttons_as = Enum.map_join(buttons_list, ", ", &applescript_string/1)

          clauses =
            ["display alert #{applescript_string(title)}"]
            |> maybe_append_non_empty(message, &"message #{applescript_string(&1)}")
            |> Kernel.++([
              "as #{alert_type}",
              "buttons {#{buttons_as}}",
              "default button 1"
            ])

          {:ok, "button returned of (#{Enum.join(clauses, " ")})"}
        end
      end

      @doc """
      Escapes a binary as a double-quoted AppleScript string literal.
      """
      @spec applescript_string(String.t()) :: String.t()
      def applescript_string(text) when is_binary(text) do
        escaped =
          text
          |> String.replace("\\", "\\\\")
          |> String.replace("\"", "\\\"")
          |> String.replace("\r", "\\r")
          |> String.replace("\n", "\\n")
          |> String.replace("\t", "\\t")

        ~s("#{escaped}")
      end

      defp run_open_dialog(opts_map) do
        # Prefer the compiled Cocoa helper (priv/vitro_macos_dialogs) for native
        # NSOpenPanel UX without AppleScript automation prompts, falling back
        # to osascript when the native binary is absent.
        case native_helper_path() do
          bin when is_binary(bin) ->
            with {:ok, args} <- build_open_helper_args(opts_map) do
              run_native_helper(bin, args)
            end

          nil ->
            with {:ok, script} <- build_open_file_script(opts_map) do
              run_osascript(script)
            end
        end
      end

      defp run_save_dialog(opts_map) do
        case native_helper_path() do
          bin when is_binary(bin) ->
            with {:ok, args} <- build_save_helper_args(opts_map) do
              run_native_helper(bin, args)
            end

          nil ->
            with {:ok, script} <- build_save_file_script(opts_map) do
              run_osascript(script)
            end
        end
      end

      defp run_alert_dialog(opts_map) do
        case native_helper_path() do
          bin when is_binary(bin) ->
            with {:ok, args} <- build_alert_helper_args(opts_map) do
              run_native_helper(bin, args)
            end

          nil ->
            with {:ok, script} <- build_alert_script(opts_map) do
              run_osascript(script)
            end
        end
      end

      defp build_open_helper_args(opts_map) do
        directories? = Map.get(opts_map, :directories, false) == true
        multiple? = Map.get(opts_map, :multiple, false) == true
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        filters = if directories?, do: [], else: Map.get(opts_map, :filters, [])

        with :ok <- validate_optional_string(title),
             :ok <- validate_optional_string(default_path),
             :ok <- validate_string_list(filters) do
          args =
            ["open"]
            |> maybe_append_pair("--title", title)
            |> maybe_append_pair("--default-path", default_path)
            |> maybe_append_flag_arg("--directories", directories?)
            |> maybe_append_flag_arg("--multiple", multiple?)
            |> append_repeated_pairs("--filter", filters)

          {:ok, args}
        end
      end

      defp build_save_helper_args(opts_map) do
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        default_name = Map.get(opts_map, :default_name)

        with :ok <- validate_optional_string(title),
             :ok <- validate_optional_string(default_path),
             :ok <- validate_optional_string(default_name) do
          args =
            ["save"]
            |> maybe_append_pair("--title", title)
            |> maybe_append_pair("--default-path", default_path)
            |> maybe_append_pair("--default-name", default_name)

          {:ok, args}
        end
      end

      defp build_alert_helper_args(opts_map) do
        title = Map.get(opts_map, :title, "Alert")
        message = Map.get(opts_map, :message, "")
        kind = Map.get(opts_map, :kind, :info)
        buttons = Map.get(opts_map, :buttons, ["OK"])

        with :ok <- validate_string(title),
             :ok <- validate_optional_string(message),
             :ok <- validate_string_list(buttons) do
          kind_str =
            case kind do
              :warning -> "warning"
              :error -> "critical"
              :critical -> "critical"
              _ -> "info"
            end

          buttons_list =
            case buttons do
              [] -> ["OK"]
              list -> Enum.take(list, 3)
            end

          args =
            ["alert", "--title", title, "--kind", kind_str]
            |> maybe_append_non_empty_pair("--message", message)
            |> append_repeated_pairs("--button", buttons_list)

          {:ok, args}
        end
      end

      defp run_native_helper(bin, args) do
        # vitro_macos_dialogs signals user cancellation via exit status 1.
        case System.cmd(bin, args, stderr_to_stdout: true) do
          {output, 0} -> {:ok, output}
          {_output, 1} -> :cancel
          {output, code} -> {:error, {:vitro_macos_dialogs_failed, code, String.trim(output)}}
        end
      end

      defp maybe_append_pair(args, _flag, nil), do: args
      defp maybe_append_pair(args, flag, val), do: args ++ [flag, val]

      defp maybe_append_non_empty_pair(args, _flag, nil), do: args
      defp maybe_append_non_empty_pair(args, _flag, ""), do: args
      defp maybe_append_non_empty_pair(args, flag, val), do: args ++ [flag, val]

      defp maybe_append_flag_arg(args, _flag, false), do: args
      defp maybe_append_flag_arg(args, flag, true), do: args ++ [flag]

      defp append_repeated_pairs(args, _flag, []), do: args

      defp append_repeated_pairs(args, flag, values) do
        args ++ Enum.flat_map(values, &[flag, &1])
      end

      defp run_osascript(script) do
        with :ok <- Vitro.Desktop.__ensure_macos__(),
             osascript when is_binary(osascript) <- System.find_executable("osascript") do
          case System.cmd(osascript, ["-e", script], stderr_to_stdout: true) do
            {output, 0} ->
              {:ok, output}

            {output, code} ->
              if cancelled_output?(output) do
                :cancel
              else
                {:error, {:osascript_failed, code, String.trim(output)}}
              end
          end
        else
          nil -> {:error, :osascript_not_found}
          {:error, _} = err -> err
        end
      end

      defp cancelled_output?(output) do
        String.contains?(output, "(-128)") or
          String.contains?(String.downcase(output), "user canceled")
      end

      defp normalize_opts(opts) when is_list(opts), do: Map.new(opts)
      defp normalize_opts(opts) when is_map(opts), do: opts

      defp validate_string(val) when is_binary(val), do: Vitro.Desktop.__check_no_nul__(val)
      defp validate_string(other), do: {:error, {:invalid_string, other}}

      defp validate_optional_string(nil), do: :ok
      defp validate_optional_string(val), do: validate_string(val)

      defp validate_string_list(list) when is_list(list) do
        Enum.reduce_while(list, :ok, fn item, :ok ->
          case validate_string(item) do
            :ok -> {:cont, :ok}
            err -> {:halt, err}
          end
        end)
      end

      defp validate_string_list(other), do: {:error, {:invalid_list, other}}

      defp maybe_append_clause(clauses, nil, _builder), do: clauses
      defp maybe_append_clause(clauses, val, builder), do: clauses ++ [builder.(val)]

      defp maybe_append_non_empty(clauses, nil, _builder), do: clauses
      defp maybe_append_non_empty(clauses, "", _builder), do: clauses
      defp maybe_append_non_empty(clauses, val, builder), do: clauses ++ [builder.(val)]

      defp maybe_append_filters(clauses, []), do: clauses

      defp maybe_append_filters(clauses, filters) do
        types =
          filters
          |> Enum.map(&String.trim_leading(&1, "."))
          |> Enum.reject(&(&1 == ""))
          |> Enum.map_join(", ", &applescript_string/1)

        if types == "", do: clauses, else: clauses ++ ["of type {#{types}}"]
      end

      defp maybe_append_flag(clauses, false, _flag), do: clauses
      defp maybe_append_flag(clauses, true, flag), do: clauses ++ [flag]
    end

    defmodule Linux do
      @moduledoc """
      Linux `Vitro.Desktop.Dialogs` implementation backed by `zenity` or `kdialog`.
      """

      @behaviour Vitro.Desktop.Dialogs

      @doc """
      Opens a native Linux file (or directory) chooser dialog.
      """
      @spec open_file() :: Vitro.Desktop.Dialogs.open_result()
      def open_file, do: open_file(__MODULE__, [])

      @doc """
      Opens a native Linux file (or directory) chooser dialog with `opts` (or
      against `server`).
      """
      @spec open_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(opts) when is_list(opts) or is_map(opts), do: open_file(__MODULE__, opts)
      def open_file(server), do: open_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Opens a native Linux file (or directory) chooser dialog with explicit
      `server` and `opts`.
      """
      @spec open_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        multiple? = Map.get(opts_map, :multiple, false) == true

        with :ok <- Vitro.Desktop.__ensure_linux__(),
             {:ok, backend, bin} <- find_backend(),
             {:ok, args} <- build_open_args(backend, opts_map),
             {:ok, output} <- run_backend(backend, bin, args) do
          if multiple? do
            sep = if backend == :zenity, do: "|", else: "\n"
            paths = output |> String.trim_trailing("\n") |> String.split(sep, trim: true)
            {:ok, paths}
          else
            {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
          end
        end
      end

      @doc """
      Opens a native Linux save-file dialog.
      """
      @spec save_file() :: Vitro.Desktop.Dialogs.save_result()
      def save_file, do: save_file(__MODULE__, [])

      @doc """
      Opens a native Linux save-file dialog with `opts` (or against `server`).
      """
      @spec save_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(opts) when is_list(opts) or is_map(opts), do: save_file(__MODULE__, opts)
      def save_file(server), do: save_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Opens a native Linux save-file dialog with explicit `server` and `opts`.
      """
      @spec save_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)

        with :ok <- Vitro.Desktop.__ensure_linux__(),
             {:ok, backend, bin} <- find_backend(),
             {:ok, args} <- build_save_args(backend, opts_map),
             {:ok, output} <- run_backend(backend, bin, args) do
          {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
        end
      end

      @doc """
      Displays a native Linux alert dialog.
      """
      @spec alert(term() | Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title) when is_binary(title), do: alert(__MODULE__, %{title: title})
      def alert(opts) when is_list(opts) or is_map(opts), do: alert(__MODULE__, opts)
      def alert(server), do: alert(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Displays a native Linux alert dialog with `opts` or `title`.
      """
      @spec alert(term(), Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title, opts) when is_binary(title) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        alert(__MODULE__, Map.put(opts_map, :title, title))
      end

      def alert(server, title) when is_binary(title), do: alert(server, %{title: title})

      def alert(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        buttons = normalize_buttons(Map.get(opts_map, :buttons, ["OK"]))

        with :ok <- Vitro.Desktop.__ensure_linux__(),
             {:ok, backend, bin} <- find_backend(),
             {:ok, args} <- build_alert_args(backend, opts_map) do
          case run_backend(backend, bin, args) do
            {:ok, _output} ->
              {:ok, List.first(buttons) || "OK"}

            :cancel when length(buttons) >= 2 ->
              {:ok, Enum.at(buttons, 1)}

            :cancel ->
              :cancel

            {:error, _} = err ->
              err
          end
        end
      end

      @doc """
      Displays a native Linux alert dialog with explicit `title` and `opts`.
      """
      @spec alert(term(), String.t(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(server, title, opts)
          when is_binary(title) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        alert(server, Map.put(opts_map, :title, title))
      end

      @doc """
      Builds `zenity` CLI arguments for `open_file/2`.
      """
      @spec build_zenity_open_args(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_zenity_open_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        directories? = Map.get(opts_map, :directories, false) == true
        multiple? = Map.get(opts_map, :multiple, false) == true
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        filters = if directories?, do: [], else: Map.get(opts_map, :filters, [])

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_string_list__(filters) do
          args =
            ["--file-selection"]
            |> maybe_add_flag(directories?, "--directory")
            |> maybe_add_flags(multiple?, ["--multiple", "--separator=|"])
            |> maybe_add_flag_val("--title", title)
            |> maybe_add_flag_val("--filename", default_path)
            |> append_zenity_filters(filters)

          {:ok, args}
        end
      end

      @doc """
      Builds `zenity` CLI arguments for `save_file/2`.
      """
      @spec build_zenity_save_args(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_zenity_save_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        default_name = Map.get(opts_map, :default_name)

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_name) do
          filename = join_default_target(default_path, default_name)

          args =
            ["--file-selection", "--save", "--confirm-overwrite"]
            |> maybe_add_flag_val("--title", title)
            |> maybe_add_flag_val("--filename", filename)

          {:ok, args}
        end
      end

      @doc """
      Builds `zenity` CLI arguments for `alert/2`.
      """
      @spec build_zenity_alert_args(Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_zenity_alert_args(title) when is_binary(title) do
        build_zenity_alert_args(%{title: title})
      end

      def build_zenity_alert_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title, "Alert")
        message = Map.get(opts_map, :message, "")
        kind = Map.get(opts_map, :kind, :info)
        buttons = normalize_buttons(Map.get(opts_map, :buttons, ["OK"]))

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(message),
             :ok <- Vitro.Desktop.__validate_string_list__(buttons) do
          mode_flag =
            cond do
              length(buttons) >= 2 -> "--question"
              kind == :warning -> "--warning"
              kind in [:error, :critical] -> "--error"
              true -> "--info"
            end

          text_val = if message in [nil, ""], do: title, else: message

          args =
            [mode_flag, "--title", title, "--text", text_val]
            |> maybe_add_zenity_buttons(mode_flag, buttons)

          {:ok, args}
        end
      end

      @doc """
      Builds `kdialog` CLI arguments for `open_file/2`.
      """
      @spec build_kdialog_open_args(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_kdialog_open_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        directories? = Map.get(opts_map, :directories, false) == true
        multiple? = Map.get(opts_map, :multiple, false) == true
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        filters = if directories?, do: [], else: Map.get(opts_map, :filters, [])

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_string_list__(filters) do
          verb = if directories?, do: "--getexistingdirectory", else: "--getopenfilename"
          start_dir = default_path || "."

          args =
            [verb, start_dir]
            |> append_kdialog_filters(directories?, filters)
            |> maybe_add_flags(multiple?, ["--multiple", "--separate-output"])
            |> maybe_add_pair("--title", title)

          {:ok, args}
        end
      end

      @doc """
      Builds `kdialog` CLI arguments for `save_file/2`.
      """
      @spec build_kdialog_save_args(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_kdialog_save_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        default_name = Map.get(opts_map, :default_name)

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_name) do
          target = join_default_target(default_path, default_name) || "."

          args =
            ["--getsavefilename", target]
            |> maybe_add_pair("--title", title)

          {:ok, args}
        end
      end

      @doc """
      Builds `kdialog` CLI arguments for `alert/2`.
      """
      @spec build_kdialog_alert_args(Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              {:ok, [String.t()]} | {:error, term()}
      def build_kdialog_alert_args(title) when is_binary(title) do
        build_kdialog_alert_args(%{title: title})
      end

      def build_kdialog_alert_args(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title, "Alert")
        message = Map.get(opts_map, :message, "")
        kind = Map.get(opts_map, :kind, :info)
        buttons = normalize_buttons(Map.get(opts_map, :buttons, ["OK"]))

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(message),
             :ok <- Vitro.Desktop.__validate_string_list__(buttons) do
          mode_flag =
            cond do
              length(buttons) >= 2 -> "--yesno"
              kind == :warning -> "--sorry"
              kind in [:error, :critical] -> "--error"
              true -> "--msgbox"
            end

          text_val = if message in [nil, ""], do: title, else: message
          {:ok, [mode_flag, text_val, "--title", title]}
        end
      end

      defp find_backend do
        cond do
          bin = System.find_executable("zenity") -> {:ok, :zenity, bin}
          bin = System.find_executable("kdialog") -> {:ok, :kdialog, bin}
          true -> {:error, :dialog_backend_not_found}
        end
      end

      defp build_open_args(:zenity, opts_map), do: build_zenity_open_args(opts_map)
      defp build_open_args(:kdialog, opts_map), do: build_kdialog_open_args(opts_map)

      defp build_save_args(:zenity, opts_map), do: build_zenity_save_args(opts_map)
      defp build_save_args(:kdialog, opts_map), do: build_kdialog_save_args(opts_map)

      defp build_alert_args(:zenity, opts_map), do: build_zenity_alert_args(opts_map)
      defp build_alert_args(:kdialog, opts_map), do: build_kdialog_alert_args(opts_map)

      defp run_backend(backend, bin, args) do
        case System.cmd(bin, args, stderr_to_stdout: true) do
          {output, 0} -> {:ok, output}
          {_output, 1} -> :cancel
          {output, code} -> {:error, {:"#{backend}_failed", code, String.trim(output)}}
        end
      end

      defp normalize_buttons([]), do: ["OK"]
      defp normalize_buttons(list) when is_list(list), do: list
      defp normalize_buttons(_), do: ["OK"]

      defp maybe_add_flag(args, false, _flag), do: args
      defp maybe_add_flag(args, true, flag), do: args ++ [flag]

      defp maybe_add_flags(args, false, _flags), do: args
      defp maybe_add_flags(args, true, flags), do: args ++ flags

      defp maybe_add_flag_val(args, _flag, nil), do: args
      defp maybe_add_flag_val(args, flag, val), do: args ++ ["#{flag}=#{val}"]

      defp maybe_add_pair(args, _flag, nil), do: args
      defp maybe_add_pair(args, flag, val), do: args ++ [flag, val]

      defp append_zenity_filters(args, []), do: args

      defp append_zenity_filters(args, filters) do
        patterns =
          filters
          |> Enum.map(&String.trim_leading(&1, "."))
          |> Enum.reject(&(&1 == ""))
          |> Enum.map_join(" ", &"*.#{&1}")

        if patterns == "", do: args, else: args ++ ["--file-filter=#{patterns}"]
      end

      defp append_kdialog_filters(args, true, _filters), do: args
      defp append_kdialog_filters(args, false, []), do: args

      defp append_kdialog_filters(args, false, filters) do
        patterns =
          filters
          |> Enum.map(&String.trim_leading(&1, "."))
          |> Enum.reject(&(&1 == ""))
          |> Enum.map_join(" ", &"*.#{&1}")

        if patterns == "", do: args, else: args ++ [patterns]
      end

      defp maybe_add_zenity_buttons(args, "--question", [yes_btn, no_btn | _]) do
        args ++ ["--ok-label=#{yes_btn}", "--cancel-label=#{no_btn}"]
      end

      defp maybe_add_zenity_buttons(args, _mode, [ok_btn | _]) do
        args ++ ["--ok-label=#{ok_btn}"]
      end

      defp join_default_target(nil, nil), do: nil
      defp join_default_target(path, nil), do: path
      defp join_default_target(nil, name), do: name
      defp join_default_target(path, name), do: Path.join(path, name)
    end

    defmodule Windows do
      @moduledoc """
      Windows `Vitro.Desktop.Dialogs` implementation backed by PowerShell WinForms
      (`OpenFileDialog`, `FolderBrowserDialog`, `SaveFileDialog`, and `MessageBox`).
      """

      @behaviour Vitro.Desktop.Dialogs

      @doc """
      Opens a native Windows file (or directory) chooser dialog.
      """
      @spec open_file() :: Vitro.Desktop.Dialogs.open_result()
      def open_file, do: open_file(__MODULE__, [])

      @doc """
      Opens a native Windows file (or directory) chooser dialog with `opts` (or
      against `server`).
      """
      @spec open_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(opts) when is_list(opts) or is_map(opts), do: open_file(__MODULE__, opts)
      def open_file(server), do: open_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Opens a native Windows file (or directory) chooser dialog with explicit
      `server` and `opts`.
      """
      @spec open_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.open_result()
      def open_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        multiple? = Map.get(opts_map, :multiple, false) == true

        with :ok <- Vitro.Desktop.__ensure_windows__(),
             {:ok, script} <- build_open_file_script(opts_map),
             {:ok, output} <- run_powershell(script) do
          if multiple? do
            paths = String.split(output, ["\r\n", "\n", "\r"], trim: true)
            {:ok, paths}
          else
            {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
          end
        end
      end

      @doc """
      Opens a native Windows save-file dialog.
      """
      @spec save_file() :: Vitro.Desktop.Dialogs.save_result()
      def save_file, do: save_file(__MODULE__, [])

      @doc """
      Opens a native Windows save-file dialog with `opts` (or against `server`).
      """
      @spec save_file(term() | Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(opts) when is_list(opts) or is_map(opts), do: save_file(__MODULE__, opts)
      def save_file(server), do: save_file(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Opens a native Windows save-file dialog with explicit `server` and `opts`.
      """
      @spec save_file(term(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.save_result()
      def save_file(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)

        with :ok <- Vitro.Desktop.__ensure_windows__(),
             {:ok, script} <- build_save_file_script(opts_map),
             {:ok, output} <- run_powershell(script) do
          {:ok, String.trim_trailing(output, "\n") |> String.trim_trailing("\r")}
        end
      end

      @doc """
      Displays a native Windows alert dialog.
      """
      @spec alert(term() | Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title) when is_binary(title), do: alert(__MODULE__, %{title: title})
      def alert(opts) when is_list(opts) or is_map(opts), do: alert(__MODULE__, opts)
      def alert(server), do: alert(server, [])

      @impl Vitro.Desktop.Dialogs
      @doc """
      Displays a native Windows alert dialog with `opts` or `title`.
      """
      @spec alert(term(), Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(title, opts) when is_binary(title) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        alert(__MODULE__, Map.put(opts_map, :title, title))
      end

      def alert(server, title) when is_binary(title), do: alert(server, %{title: title})

      def alert(_server, opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        buttons = normalize_buttons(Map.get(opts_map, :buttons, ["OK"]))

        with :ok <- Vitro.Desktop.__ensure_windows__(),
             {:ok, script} <- build_alert_script(opts_map),
             {:ok, output} <- run_powershell(script) do
          case String.trim(output) do
            res when res in ["Cancel", "No"] and length(buttons) < 2 -> :cancel
            res when res in ["Cancel", "No"] -> {:ok, Enum.at(buttons, 1)}
            _ -> {:ok, List.first(buttons) || "OK"}
          end
        end
      end

      @doc """
      Displays a native Windows alert dialog with explicit `title` and `opts`.
      """
      @spec alert(term(), String.t(), Vitro.Desktop.Dialogs.dialog_opts()) ::
              Vitro.Desktop.Dialogs.alert_result()
      def alert(server, title, opts)
          when is_binary(title) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        alert(server, Map.put(opts_map, :title, title))
      end

      @doc """
      Builds the PowerShell WinForms script for `open_file/2`.
      """
      @spec build_open_file_script(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, String.t()} | {:error, term()}
      def build_open_file_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        directories? = Map.get(opts_map, :directories, false) == true
        multiple? = Map.get(opts_map, :multiple, false) == true
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        filters = if directories?, do: [], else: Map.get(opts_map, :filters, [])

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_string_list__(filters) do
          script =
            if directories? do
              [
                "Add-Type -AssemblyName System.Windows.Forms",
                "$dlg = New-Object System.Windows.Forms.FolderBrowserDialog",
                if(title, do: "$dlg.Description = #{powershell_string(title)}"),
                if(default_path, do: "$dlg.SelectedPath = #{powershell_string(default_path)}"),
                "if ($dlg.ShowDialog() -eq 'OK') { Write-Output $dlg.SelectedPath } else { exit 1 }"
              ]
              |> Enum.reject(&is_nil/1)
              |> Enum.join("; ")
            else
              filter_str = build_winforms_filter(filters)

              [
                "Add-Type -AssemblyName System.Windows.Forms",
                "$dlg = New-Object System.Windows.Forms.OpenFileDialog",
                if(title, do: "$dlg.Title = #{powershell_string(title)}"),
                if(default_path, do: "$dlg.InitialDirectory = #{powershell_string(default_path)}"),
                if(filter_str, do: "$dlg.Filter = #{powershell_string(filter_str)}"),
                if(multiple?, do: "$dlg.Multiselect = $true"),
                if(multiple?,
                  do:
                    "if ($dlg.ShowDialog() -eq 'OK') { $dlg.FileNames | ForEach-Object { Write-Output $_ } } else { exit 1 }",
                  else:
                    "if ($dlg.ShowDialog() -eq 'OK') { Write-Output $dlg.FileName } else { exit 1 }"
                )
              ]
              |> Enum.reject(&is_nil/1)
              |> Enum.join("; ")
            end

          {:ok, script}
        end
      end

      @doc """
      Builds the PowerShell WinForms script for `save_file/2`.
      """
      @spec build_save_file_script(Vitro.Desktop.Dialogs.dialog_opts()) ::
              {:ok, String.t()} | {:error, term()}
      def build_save_file_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title)
        default_path = Map.get(opts_map, :default_path)
        default_name = Map.get(opts_map, :default_name)

        with :ok <- Vitro.Desktop.__validate_optional_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_path),
             :ok <- Vitro.Desktop.__validate_optional_string__(default_name) do
          script =
            [
              "Add-Type -AssemblyName System.Windows.Forms",
              "$dlg = New-Object System.Windows.Forms.SaveFileDialog",
              if(title, do: "$dlg.Title = #{powershell_string(title)}"),
              if(default_path, do: "$dlg.InitialDirectory = #{powershell_string(default_path)}"),
              if(default_name, do: "$dlg.FileName = #{powershell_string(default_name)}"),
              "if ($dlg.ShowDialog() -eq 'OK') { Write-Output $dlg.FileName } else { exit 1 }"
            ]
            |> Enum.reject(&is_nil/1)
            |> Enum.join("; ")

          {:ok, script}
        end
      end

      @doc """
      Builds the PowerShell WinForms script for `alert/2`.
      """
      @spec build_alert_script(Vitro.Desktop.Dialogs.dialog_opts() | String.t()) ::
              {:ok, String.t()} | {:error, term()}
      def build_alert_script(title) when is_binary(title) do
        build_alert_script(%{title: title})
      end

      def build_alert_script(opts) when is_list(opts) or is_map(opts) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        title = Map.get(opts_map, :title, "Alert")
        message = Map.get(opts_map, :message, "")
        kind = Map.get(opts_map, :kind, :info)
        buttons = normalize_buttons(Map.get(opts_map, :buttons, ["OK"]))

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_optional_string__(message),
             :ok <- Vitro.Desktop.__validate_string_list__(buttons) do
          mb_buttons = if length(buttons) >= 2, do: "OKCancel", else: "OK"

          mb_icon =
            case kind do
              :warning -> "Warning"
              :error -> "Error"
              :critical -> "Error"
              _ -> "Information"
            end

          text_val = if message in [nil, ""], do: title, else: message

          script =
            "Add-Type -AssemblyName System.Windows.Forms; " <>
              "$res = [System.Windows.Forms.MessageBox]::Show(#{powershell_string(text_val)}, #{powershell_string(title)}, '#{mb_buttons}', '#{mb_icon}'); " <>
              "Write-Output $res.ToString()"

          {:ok, script}
        end
      end

      @doc """
      Escapes a binary as a single-quoted PowerShell string literal.
      """
      @spec powershell_string(String.t()) :: String.t()
      def powershell_string(text) when is_binary(text) do
        Vitro.Desktop.__powershell_string__(text)
      end

      defp run_powershell(script) do
        case Vitro.Desktop.__find_powershell__() do
          nil ->
            {:error, :powershell_not_found}

          ps ->
            case System.cmd(ps, ["-NoProfile", "-NonInteractive", "-STA", "-Command", script],
                   stderr_to_stdout: true
                 ) do
              {output, 0} -> {:ok, output}
              {_output, 1} -> :cancel
              {output, code} -> {:error, {:powershell_failed, code, String.trim(output)}}
            end
        end
      end

      defp normalize_buttons([]), do: ["OK"]
      defp normalize_buttons(list) when is_list(list), do: list
      defp normalize_buttons(_), do: ["OK"]

      defp build_winforms_filter([]), do: nil

      defp build_winforms_filter(filters) do
        patterns =
          filters
          |> Enum.map(&String.trim_leading(&1, "."))
          |> Enum.reject(&(&1 == ""))
          |> Enum.map_join(";", &"*.#{&1}")

        if patterns == "", do: nil, else: "Files (#{patterns})|#{patterns}|All Files (*.*)|*.*"
      end
    end

    @doc """
    Returns the native `Vitro.Desktop.Dialogs` backend module for the current OS.
    """
    @spec platform() :: module()
    def platform do
      case :os.type() do
        {:unix, :darwin} -> __MODULE__.MacOS
        {:unix, _} -> __MODULE__.Linux
        {:win32, _} -> __MODULE__.Windows
      end
    end
  end

  defmodule Notifications do
    @moduledoc """
    Behaviour and cross-platform implementations for native desktop notifications.
    """

    @type notify_opts :: keyword() | map()
    @type notify_result :: :ok | {:error, term()}

    @callback notify(title :: String.t(), body :: String.t(), opts :: notify_opts()) ::
                notify_result()

    @doc """
    Returns the native `Vitro.Desktop.Notifications` backend module for the
    current OS.
    """
    @spec platform() :: module()
    def platform do
      case :os.type() do
        {:unix, :darwin} -> __MODULE__.MacOS
        {:unix, _} -> __MODULE__.Linux
        {:win32, _} -> __MODULE__.Windows
      end
    end

    @doc """
    Dispatches a desktop notification through `opts[:backend]` (defaulting to
    `Vitro.Desktop.Notifications.platform/0`).
    """
    @spec notify(String.t(), String.t(), notify_opts()) :: notify_result()
    def notify(title, body, opts \\ [])
        when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
      opts_map = Vitro.Desktop.__normalize_opts__(opts)

      case Map.get(opts_map, :backend, platform()) do
        {mod, server} when is_atom(mod) ->
          mod.notify(server, title, body, opts_map)

        mod when is_atom(mod) ->
          mod.notify(title, body, opts_map)
      end
    end

    defmodule MacOS do
      @moduledoc """
      macOS `Vitro.Desktop.Notifications` implementation preferring
      `priv/vitro_macos_dialogs notify` and falling back to `osascript`.
      """

      @behaviour Vitro.Desktop.Notifications

      @impl Vitro.Desktop.Notifications
      @doc """
      Displays a macOS desktop notification with `title` and `body`.
      """
      @spec notify(String.t(), String.t(), Vitro.Desktop.Notifications.notify_opts()) ::
              Vitro.Desktop.Notifications.notify_result()
      def notify(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        subtitle = Map.get(opts_map, :subtitle)

        with :ok <- Vitro.Desktop.__ensure_macos__(),
             :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_string__(body),
             :ok <- Vitro.Desktop.__validate_optional_string__(subtitle) do
          case Vitro.Desktop.Dialogs.MacOS.native_helper_path() do
            bin when is_binary(bin) ->
              run_native_notify(bin, title, body)

            nil ->
              run_osascript_notify(title, body, opts_map)
          end
        end
      end

      @doc """
      Builds the escaped AppleScript `display notification` command.
      """
      @spec build_notification_script(
              String.t(),
              String.t(),
              Vitro.Desktop.Notifications.notify_opts()
            ) :: {:ok, String.t()} | {:error, term()}
      def build_notification_script(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        subtitle = Map.get(opts_map, :subtitle)
        sound = Map.get(opts_map, :sound)

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_string__(body),
             :ok <- Vitro.Desktop.__validate_optional_string__(subtitle),
             :ok <- Vitro.Desktop.__validate_optional_string__(sound) do
          clauses = [
            "display notification #{Vitro.Desktop.Dialogs.MacOS.applescript_string(body)}",
            "with title #{Vitro.Desktop.Dialogs.MacOS.applescript_string(title)}"
          ]

          clauses =
            if is_binary(subtitle) and subtitle != "" do
              clauses ++
                ["subtitle #{Vitro.Desktop.Dialogs.MacOS.applescript_string(subtitle)}"]
            else
              clauses
            end

          clauses =
            if is_binary(sound) and sound != "" do
              clauses ++ ["sound name #{Vitro.Desktop.Dialogs.MacOS.applescript_string(sound)}"]
            else
              clauses
            end

          {:ok, Enum.join(clauses, " ")}
        end
      end

      defp run_native_notify(bin, title, body) do
        case System.cmd(bin, ["notify", "--title", title, "--body", body], stderr_to_stdout: true) do
          {_out, 0} -> :ok
          {out, code} -> {:error, {:vitro_macos_dialogs_failed, code, String.trim(out)}}
        end
      end

      defp run_osascript_notify(title, body, opts_map) do
        with {:ok, script} <- build_notification_script(title, body, opts_map),
             osascript when is_binary(osascript) <- System.find_executable("osascript") do
          case System.cmd(osascript, ["-e", script], stderr_to_stdout: true) do
            {_out, 0} -> :ok
            {out, code} -> {:error, {:osascript_failed, code, String.trim(out)}}
          end
        else
          nil -> {:error, :osascript_not_found}
          {:error, _} = err -> err
        end
      end
    end

    defmodule Linux do
      @moduledoc """
      Linux `Vitro.Desktop.Notifications` implementation backed by `notify-send`.
      """

      @behaviour Vitro.Desktop.Notifications

      @impl Vitro.Desktop.Notifications
      @doc """
      Displays a Linux desktop notification via `notify-send`.
      """
      @spec notify(String.t(), String.t(), Vitro.Desktop.Notifications.notify_opts()) ::
              Vitro.Desktop.Notifications.notify_result()
      def notify(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        with :ok <- Vitro.Desktop.__ensure_linux__(),
             {:ok, args} <- build_notify_send_args(title, body, opts),
             notify_send when is_binary(notify_send) <- System.find_executable("notify-send") do
          case System.cmd(notify_send, args, stderr_to_stdout: true) do
            {_out, 0} -> :ok
            {out, code} -> {:error, {:notify_send_failed, code, String.trim(out)}}
          end
        else
          nil -> {:error, :notify_send_not_found}
          {:error, _} = err -> err
        end
      end

      @doc """
      Builds `notify-send` CLI arguments for `notify/3`.
      """
      @spec build_notify_send_args(
              String.t(),
              String.t(),
              Vitro.Desktop.Notifications.notify_opts()
            ) :: {:ok, [String.t()]} | {:error, term()}
      def build_notify_send_args(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        app_name = Map.get(opts_map, :app_name)
        icon = Map.get(opts_map, :icon)
        urgency = Map.get(opts_map, :urgency)
        expire_ms = Map.get(opts_map, :expire_ms)

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_string__(body),
             :ok <- Vitro.Desktop.__validate_optional_string__(app_name),
             :ok <- Vitro.Desktop.__validate_optional_string__(icon) do
          args =
            []
            |> maybe_add_pair("--app-name", app_name)
            |> maybe_add_pair("--icon", icon)
            |> maybe_add_urgency(urgency)
            |> maybe_add_expire(expire_ms)
            |> Kernel.++([title, body])

          {:ok, args}
        end
      end

      defp maybe_add_pair(args, _flag, nil), do: args
      defp maybe_add_pair(args, flag, val), do: args ++ [flag, val]

      defp maybe_add_urgency(args, u) when u in [:low, :normal, :critical] do
        args ++ ["--urgency", Atom.to_string(u)]
      end

      defp maybe_add_urgency(args, u) when u in ["low", "normal", "critical"] do
        args ++ ["--urgency", u]
      end

      defp maybe_add_urgency(args, _), do: args

      defp maybe_add_expire(args, ms) when is_integer(ms) and ms > 0 do
        args ++ ["--expire-time", Integer.to_string(ms)]
      end

      defp maybe_add_expire(args, _), do: args
    end

    defmodule Windows do
      @moduledoc """
      Windows `Vitro.Desktop.Notifications` implementation backed by PowerShell
      WinForms `NotifyIcon` balloon notifications.
      """

      @behaviour Vitro.Desktop.Notifications

      @impl Vitro.Desktop.Notifications
      @doc """
      Displays a Windows desktop notification via PowerShell WinForms `NotifyIcon`.
      """
      @spec notify(String.t(), String.t(), Vitro.Desktop.Notifications.notify_opts()) ::
              Vitro.Desktop.Notifications.notify_result()
      def notify(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        with :ok <- Vitro.Desktop.__ensure_windows__(),
             {:ok, script} <- build_notification_script(title, body, opts),
             ps when is_binary(ps) <- Vitro.Desktop.__find_powershell__() do
          case System.cmd(ps, ["-NoProfile", "-NonInteractive", "-Command", script],
                 stderr_to_stdout: true
               ) do
            {_out, 0} -> :ok
            {out, code} -> {:error, {:powershell_failed, code, String.trim(out)}}
          end
        else
          nil -> {:error, :powershell_not_found}
          {:error, _} = err -> err
        end
      end

      @doc """
      Builds the PowerShell script used by `Windows.notify/3`.
      """
      @spec build_notification_script(
              String.t(),
              String.t(),
              Vitro.Desktop.Notifications.notify_opts()
            ) :: {:ok, String.t()} | {:error, term()}
      def build_notification_script(title, body, opts \\ [])
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        timeout_ms = max(500, Map.get(opts_map, :expire_ms, 3000))

        icon_kind =
          case Map.get(opts_map, :urgency) do
            :critical -> "Error"
            "critical" -> "Error"
            :warning -> "Warning"
            "warning" -> "Warning"
            _ -> "Info"
          end

        with :ok <- Vitro.Desktop.__validate_string__(title),
             :ok <- Vitro.Desktop.__validate_string__(body) do
          script =
            "Add-Type -AssemblyName System.Windows.Forms; " <>
              "Add-Type -AssemblyName System.Drawing; " <>
              "$n = New-Object System.Windows.Forms.NotifyIcon; " <>
              "$n.Icon = [System.Drawing.SystemIcons]::Information; " <>
              "$n.Visible = $true; " <>
              "$n.ShowBalloonTip(#{timeout_ms}, #{Vitro.Desktop.__powershell_string__(title)}, #{Vitro.Desktop.__powershell_string__(body)}, '#{icon_kind}'); " <>
              "Start-Sleep -Milliseconds 200; $n.Dispose()"

          {:ok, script}
        end
      end
    end

    defmodule Memory do
      @moduledoc """
      In-memory `Vitro.Desktop.Notifications` GenServer that records sent
      notifications for deterministic testing.
      """

      use GenServer

      @behaviour Vitro.Desktop.Notifications

      @doc """
      Starts an in-memory notifications GenServer.

      Accepts `:name` and `:result` (default `:ok`).
      """
      @spec start_link(keyword()) :: GenServer.on_start()
      def start_link(opts \\ []) when is_list(opts) do
        {gen_opts, init_opts} =
          case Keyword.pop(opts, :name) do
            {nil, rest} -> {[], rest}
            {name, rest} -> {[name: name], rest}
          end

        GenServer.start_link(__MODULE__, init_opts, gen_opts)
      end

      @impl Vitro.Desktop.Notifications
      @doc """
      Records a notification on the registered `Vitro.Desktop.Notifications.Memory`
      server (or `opts[:server]`).
      """
      @spec notify(String.t(), String.t(), Vitro.Desktop.Notifications.notify_opts()) ::
              Vitro.Desktop.Notifications.notify_result()
      def notify(title, body, opts \\ [])

      def notify(title, body, opts)
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        opts_map = Vitro.Desktop.__normalize_opts__(opts)
        server = Map.get(opts_map, :server, __MODULE__)

        if is_atom(server) and Process.whereis(server) == nil do
          {:error, :not_started}
        else
          GenServer.call(server, {:notify, title, body, opts_map})
        end
      end

      def notify(server, title, body) when is_binary(title) and is_binary(body) do
        notify(server, title, body, [])
      end

      @doc """
      Records a notification on `server` with explicit `title`, `body`, and `opts`.
      """
      @spec notify(
              GenServer.server(),
              String.t(),
              String.t(),
              Vitro.Desktop.Notifications.notify_opts()
            ) :: Vitro.Desktop.Notifications.notify_result()
      def notify(server, title, body, opts)
          when is_binary(title) and is_binary(body) and (is_list(opts) or is_map(opts)) do
        GenServer.call(server, {:notify, title, body, Vitro.Desktop.__normalize_opts__(opts)})
      end

      @doc """
      Returns recorded notifications in chronological order as
      `[%{title: title, body: body, opts: opts_map}]`.
      """
      @spec history(GenServer.server()) :: [map()]
      def history(server \\ __MODULE__) do
        GenServer.call(server, :history)
      end

      @doc """
      Clears all recorded notifications from `server`.
      """
      @spec clear_history(GenServer.server()) :: :ok
      def clear_history(server \\ __MODULE__) do
        GenServer.call(server, :clear_history)
      end

      @impl GenServer
      def init(opts) do
        result = Keyword.get(opts, :result, :ok)
        {:ok, %{history: [], result: result}}
      end

      @impl GenServer
      def handle_call({:notify, title, body, opts_map}, _from, state) do
        next_history =
          if state.result == :ok do
            [%{title: title, body: body, opts: opts_map} | state.history]
          else
            state.history
          end

        {:reply, state.result, %{state | history: next_history}}
      end

      def handle_call(:history, _from, state) do
        {:reply, Enum.reverse(state.history), state}
      end

      def handle_call(:clear_history, _from, state) do
        {:reply, :ok, %{state | history: []}}
      end
    end
  end

  # --- Modifier Bitmasks & Keyboard Shortcuts ---

  @doc """
  Computes the modifier bitmask for a modifier atom or list of modifier atoms.

  Matches Vitro's wire-protocol bit flags (`:shift = 0x01`, `:ctrl = 0x02`,
  `:alt = 0x04`, `:meta = 0x08`).
  """
  @spec modifiers(modifier() | [modifier()] | non_neg_integer()) :: non_neg_integer()
  def modifiers(mask) when is_integer(mask) and mask >= 0, do: mask
  def modifiers(mod) when is_atom(mod), do: modifier_bit(mod)

  def modifiers(mods) when is_list(mods) do
    Enum.reduce(mods, 0, fn mod, acc -> bor(acc, modifier_bit(mod)) end)
  end

  @doc """
  Returns `true` if `mask` has `modifier` set.
  """
  @spec has_modifier?(non_neg_integer(), modifier()) :: boolean()
  def has_modifier?(mask, mod) when is_integer(mask) and is_atom(mod) do
    bit = modifier_bit(mod)
    band(mask, bit) == bit
  end

  @doc """
  Builds a keyboard shortcut binding from `{key_code, modifiers}` and `action`.
  """
  @spec shortcut({non_neg_integer(), non_neg_integer() | [modifier()] | modifier()}, term()) ::
          shortcut()
  def shortcut({key_code, mods}, action) when is_integer(key_code) do
    %{
      key_code: key_code,
      modifiers: modifiers(mods),
      action: action
    }
  end

  @doc """
  Matches `(key_code, modifiers)` against a list of shortcut bindings.
  """
  @spec match_shortcut([shortcut()], non_neg_integer(), non_neg_integer() | [modifier()]) ::
          {:ok, term()} | :error
  def match_shortcut(bindings, key_code, mods) when is_list(bindings) and is_integer(key_code) do
    mod_mask = modifiers(mods)

    case Enum.find(bindings, fn b -> b.key_code == key_code and b.modifiers == mod_mask end) do
      %{action: action} -> {:ok, action}
      nil -> :error
    end
  end

  # --- Declarative Menu Bar & Context Menu Builders ---

  @doc """
  Builds a declarative native menu bar specification.
  """
  @spec menu_bar([map()]) :: map()
  def menu_bar(menus) when is_list(menus) do
    %{type: :menu_bar, menus: menus}
  end

  @doc """
  Builds a declarative submenu specification.
  """
  @spec menu(String.t(), [map()]) :: map()
  def menu(title, items) when is_binary(title) and is_list(items) do
    %{type: :menu, title: title, items: items}
  end

  @doc """
  Builds a declarative context menu specification.
  """
  @spec context_menu([map()]) :: map()
  def context_menu(items) when is_list(items) do
    %{type: :context_menu, items: items}
  end

  @doc """
  Builds a declarative menu item specification.
  """
  @spec menu_item(String.t(), keyword()) :: map()
  def menu_item(label, opts \\ []) when is_binary(label) and is_list(opts) do
    %{
      type: :menu_item,
      label: label,
      action: Keyword.get(opts, :action),
      shortcut: Keyword.get(opts, :shortcut),
      disabled: Keyword.get(opts, :disabled, false),
      checked: Keyword.get(opts, :checked, false)
    }
  end

  @doc """
  Builds a declarative menu separator item.
  """
  @spec separator() :: map()
  def separator do
    %{type: :separator}
  end

  # --- Declarative File Dialog & Alert Specs ---

  @doc """
  Builds a declarative open-file dialog specification.
  """
  @spec open_file_dialog(keyword()) :: map()
  def open_file_dialog(opts \\ []) when is_list(opts) do
    %{
      type: :open_file_dialog,
      title: Keyword.get(opts, :title, "Open File"),
      default_path: Keyword.get(opts, :default_path),
      filters: Keyword.get(opts, :filters, []),
      multiple: Keyword.get(opts, :multiple, false),
      directories: Keyword.get(opts, :directories, false)
    }
  end

  @doc """
  Builds a declarative save-file dialog specification.
  """
  @spec save_file_dialog(keyword()) :: map()
  def save_file_dialog(opts \\ []) when is_list(opts) do
    %{
      type: :save_file_dialog,
      title: Keyword.get(opts, :title, "Save File"),
      default_path: Keyword.get(opts, :default_path),
      default_name: Keyword.get(opts, :default_name),
      filters: Keyword.get(opts, :filters, [])
    }
  end

  @doc """
  Builds a declarative native alert dialog specification.
  """
  @spec alert(String.t(), keyword()) :: map()
  def alert(title, opts \\ []) when is_binary(title) and is_list(opts) do
    %{
      type: :alert,
      title: title,
      message: Keyword.get(opts, :message, ""),
      kind: Keyword.get(opts, :kind, :info),
      buttons: Keyword.get(opts, :buttons, ["OK"])
    }
  end

  # --- Private Helpers ---

  defp modifier_bit(:shift), do: @mod_shift
  defp modifier_bit(:ctrl), do: @mod_ctrl
  defp modifier_bit(:alt), do: @mod_alt
  defp modifier_bit(:meta), do: @mod_meta
  defp modifier_bit(:super), do: @mod_meta
  defp modifier_bit(:cmd), do: @mod_meta

  defp modifier_bit(other) do
    raise ArgumentError, "unknown modifier: #{inspect(other)}"
  end

  @doc false
  def __ensure_macos__ do
    case :os.type() do
      {:unix, :darwin} -> :ok
      other -> {:error, {:unsupported_platform, other}}
    end
  end

  @doc false
  def __ensure_linux__ do
    case :os.type() do
      {:unix, os} when os != :darwin -> :ok
      other -> {:error, {:unsupported_platform, other}}
    end
  end

  @doc false
  def __ensure_windows__ do
    case :os.type() do
      {:win32, _} -> :ok
      other -> {:error, {:unsupported_platform, other}}
    end
  end

  @doc false
  def __check_no_nul__(text) do
    # POSIX argv and AppleScript literals truncate or fail on embedded NUL bytes.
    if :binary.match(text, <<0>>) == :nomatch do
      :ok
    else
      {:error, :nul_byte_not_supported}
    end
  end

  @doc false
  def __normalize_opts__(opts) when is_list(opts), do: Map.new(opts)
  def __normalize_opts__(opts) when is_map(opts), do: opts

  @doc false
  def __validate_string__(val) when is_binary(val), do: __check_no_nul__(val)
  def __validate_string__(other), do: {:error, {:invalid_string, other}}

  @doc false
  def __validate_optional_string__(nil), do: :ok
  def __validate_optional_string__(val), do: __validate_string__(val)

  @doc false
  def __validate_string_list__(list) when is_list(list) do
    Enum.reduce_while(list, :ok, fn item, :ok ->
      case __validate_string__(item) do
        :ok -> {:cont, :ok}
        err -> {:halt, err}
      end
    end)
  end

  def __validate_string_list__(other), do: {:error, {:invalid_list, other}}

  @doc false
  def __find_powershell__ do
    System.find_executable("powershell.exe") ||
      System.find_executable("powershell") ||
      System.find_executable("pwsh")
  end

  @doc false
  def __powershell_string__(text) when is_binary(text) do
    escaped = String.replace(text, "'", "''")
    "'#{escaped}'"
  end
end
