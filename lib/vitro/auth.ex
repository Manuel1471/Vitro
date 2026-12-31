defmodule Vitro.Auth do
  @moduledoc """
  System-browser OAuth 2.0 and deep-link callback helpers for Vitro apps.

  Provides cryptographically random CSRF `state` generation, authorize URL
  construction, callback URL parsing/validation, and a pluggable
  `Vitro.Auth.Browser` behaviour with `System` (macOS/Linux/Windows) and
  `Memory` implementations.
  """

  @default_state_bytes 32

  defmodule Browser do
    @moduledoc """
    Behaviour and implementations for launching URLs in a system browser.
    """

    @callback open_url(server :: term(), url :: String.t()) :: :ok | {:error, term()}

    defmodule System do
      @moduledoc """
      Launches `http://` and `https://` URLs in the user's default system browser
      (`open` on macOS, `xdg-open` on Linux, `cmd /c start` on Windows).
      """

      @behaviour Vitro.Auth.Browser

      @doc """
      Opens `url` using the current platform's default browser launcher.
      """
      @spec open_url(String.t()) :: :ok | {:error, term()}
      def open_url(url) when is_binary(url), do: open_url(__MODULE__, url)

      @impl Vitro.Auth.Browser
      @spec open_url(term(), String.t()) :: :ok | {:error, term()}
      def open_url(_server, url) when is_binary(url) do
        with :ok <- Vitro.Auth.validate_url(url),
             {cmd, args} <- command_for_os(:os.type(), url),
             exe when is_binary(exe) <- Elixir.System.find_executable(cmd) do
          case Elixir.System.cmd(exe, args, stderr_to_stdout: true) do
            {_output, 0} ->
              :ok

            {output, code} ->
              {:error, {:browser_open_failed, code, String.trim(output)}}
          end
        else
          nil -> {:error, :browser_launcher_not_found}
          {:error, _} = err -> err
        end
      end

      def open_url(_server, other), do: {:error, {:invalid_url, other}}

      @doc """
      Returns `{executable, args}` for opening `url` on the given `:os.type/0` tuple.
      """
      @spec command_for_os({atom(), atom()}, String.t()) ::
              {String.t(), [String.t()]} | {:error, term()}
      def command_for_os({:unix, :darwin}, url), do: {"open", [url]}
      def command_for_os({:unix, _}, url), do: {"xdg-open", [url]}
      # Windows `cmd /c start` treats the first quoted arg as a window title,
      # so pass an empty title "" before the URL.
      def command_for_os({:win32, _}, url), do: {"cmd", ["/c", "start", "", url]}
      def command_for_os(other, _url), do: {:error, {:unsupported_platform, other}}
    end

    defmodule Memory do
      @moduledoc """
      In-memory `Vitro.Auth.Browser` GenServer that validates and records opened
      URLs for deterministic testing.
      """

      use GenServer

      @behaviour Vitro.Auth.Browser

      @doc """
      Starts an in-memory browser mock GenServer.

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

      @impl Vitro.Auth.Browser
      @spec open_url(GenServer.server(), String.t()) :: :ok | {:error, term()}
      def open_url(server, url) when is_binary(url) do
        with :ok <- Vitro.Auth.validate_url(url) do
          GenServer.call(server, {:open_url, url})
        end
      end

      def open_url(_server, other), do: {:error, {:invalid_url, other}}

      @doc """
      Returns all recorded URLs in chronological order.
      """
      @spec opened_urls(GenServer.server()) :: [String.t()]
      def opened_urls(server) do
        GenServer.call(server, :opened_urls)
      end

      @doc """
      Clears all recorded URLs.
      """
      @spec clear(GenServer.server()) :: :ok
      def clear(server) do
        GenServer.call(server, :clear)
      end

      @impl GenServer
      def init(opts) do
        result = Keyword.get(opts, :result, :ok)
        {:ok, %{urls: [], result: result}}
      end

      @impl GenServer
      def handle_call({:open_url, url}, _from, state) do
        next_urls = if state.result == :ok, do: [url | state.urls], else: state.urls
        {:reply, state.result, %{state | urls: next_urls}}
      end

      def handle_call(:opened_urls, _from, state) do
        {:reply, Enum.reverse(state.urls), state}
      end

      def handle_call(:clear, _from, state) do
        {:reply, :ok, %{state | urls: []}}
      end
    end
  end

  @doc """
  Generates a URL-safe cryptographically strong random CSRF state token.
  """
  @spec generate_state(pos_integer()) :: String.t()
  def generate_state(bytes \\ @default_state_bytes) when is_integer(bytes) and bytes > 0 do
    bytes
    |> :crypto.strong_rand_bytes()
    |> Base.url_encode64(padding: false)
  end

  @doc """
  Builds an OAuth authorization URL by encoding `params` with `URI.encode_query/1`
  and merging onto `base_url`.
  """
  @spec build_authorize_url(String.t(), map() | keyword()) :: String.t()
  def build_authorize_url(base_url, params)
      when is_binary(base_url) and (is_map(params) or is_list(params)) do
    normalized_params =
      params
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Enum.map(fn {k, v} -> {to_string(k), to_string(v)} end)

    if normalized_params == [] do
      base_url
    else
      uri = URI.parse(base_url)

      merged_query =
        case uri.query do
          nil ->
            Map.new(normalized_params)

          "" ->
            Map.new(normalized_params)

          existing ->
            existing
            |> URI.decode_query()
            |> Map.merge(Map.new(normalized_params))
        end

      URI.to_string(%{uri | query: URI.encode_query(merged_query)})
    end
  end

  @doc """
  Parses an OAuth deep-link or localhost callback URL, optionally validating CSRF
  `expected_state`, and handling OAuth `error` / `error_description` parameters.
  """
  @spec parse_callback_url(String.t(), String.t() | nil) ::
          {:ok, %{code: String.t(), state: String.t() | nil, params: map()}} | {:error, term()}
  def parse_callback_url(callback_url, expected_state \\ nil)

  def parse_callback_url(callback_url, expected_state) when is_binary(callback_url) do
    uri = URI.parse(callback_url)

    params =
      case uri.query do
        q when is_binary(q) and q != "" -> URI.decode_query(q)
        _ -> %{}
      end

    state = Map.get(params, "state")
    error = Map.get(params, "error")
    code = Map.get(params, "code")

    cond do
      # Validate CSRF state before inspecting error/code so forged callbacks
      # cannot spoof OAuth responses when state does not match.
      is_binary(expected_state) and state != expected_state ->
        {:error, :state_mismatch}

      is_binary(error) and error != "" ->
        {:error, {:oauth_error, error, Map.get(params, "error_description")}}

      is_binary(code) and code != "" ->
        {:ok, %{code: code, state: state, params: params}}

      true ->
        {:error, :missing_code}
    end
  end

  def parse_callback_url(other, _expected_state), do: {:error, {:invalid_url, other}}

  @doc """
  Validates that `url` is a safe `http://` or `https://` URL without control
  characters, NUL bytes, or whitespace (preventing command injection).
  """
  @spec validate_url(String.t()) :: :ok | {:error, term()}
  def validate_url(url) when is_binary(url) do
    cond do
      # Reject NUL bytes, whitespace, and non-HTTP(S) schemes before passing URLs
      # to OS launchers (`open`, `xdg-open`, `cmd /c start`).
      url == "" ->
        {:error, :invalid_url}

      :binary.match(url, <<0>>) != :nomatch ->
        {:error, :invalid_url}

      String.match?(url, ~r/[\s\r\n\t]/) ->
        {:error, :invalid_url}

      true ->
        uri = URI.parse(url)
        scheme = if is_binary(uri.scheme), do: String.downcase(uri.scheme), else: nil

        cond do
          scheme not in ["http", "https"] ->
            {:error, {:invalid_url_scheme, uri.scheme}}

          not is_binary(uri.host) or uri.host == "" ->
            {:error, :invalid_url}

          true ->
            :ok
        end
    end
  end

  def validate_url(other), do: {:error, {:invalid_url, other}}
end
