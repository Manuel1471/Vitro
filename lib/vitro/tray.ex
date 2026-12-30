defmodule Vitro.Tray do
  @moduledoc """
  Declarative system tray / macOS menu bar specification and runtime behaviour.

  Provides `tray_item/1` for constructing menu bar item specs and defines the
  `Vitro.Tray` behaviour implemented by `Vitro.Tray.Memory`.
  """

  @typedoc "Declarative system tray / menu bar item specification."
  @type tray_item :: %{
          type: :tray_item,
          title: String.t() | nil,
          symbol: String.t() | nil,
          tooltip: String.t() | nil,
          menu: [map()],
          on_click: term()
        }

  @doc """
  Updates the tray item's displayed text title.
  """
  @callback set_title(server :: GenServer.server(), title :: String.t() | nil) ::
              :ok | {:error, term()}

  @doc """
  Updates the tray item's SF Symbol / icon name.
  """
  @callback set_symbol(server :: GenServer.server(), symbol :: String.t() | nil) ::
              :ok | {:error, term()}

  @doc """
  Replaces the tray item's dropdown menu items.
  """
  @callback set_menu(server :: GenServer.server(), menu :: [map()] | map()) ::
              :ok | {:error, term()}

  @doc """
  Returns the current tray state snapshot map.
  """
  @callback get_state(server :: GenServer.server()) :: map()

  @doc """
  Subscribes `pid` to tray click notifications.
  """
  @callback subscribe(server :: GenServer.server(), pid :: pid()) :: :ok

  @doc """
  Constructs a declarative system tray / menu bar item specification.

  ## Options

    * `:title` - Text shown next to the tray icon.
    * `:symbol` - SF Symbol / icon identifier.
    * `:tooltip` - Hover tooltip text.
    * `:menu` - List of menu item specifications (e.g. from `Vitro.Desktop.menu_item/2`).
    * `:on_click` - Event tag or 0-arity callback invoked on tray click.
  """
  @spec tray_item(keyword() | map()) :: tray_item()
  def tray_item(opts \\ []) when is_list(opts) or is_map(opts) do
    opts_map = if is_list(opts), do: Map.new(opts), else: opts

    %{
      type: :tray_item,
      title: Map.get(opts_map, :title),
      symbol: Map.get(opts_map, :symbol),
      tooltip: Map.get(opts_map, :tooltip),
      menu: normalize_menu(Map.get(opts_map, :menu, [])),
      on_click: Map.get(opts_map, :on_click)
    }
  end

  defp normalize_menu(nil), do: []
  defp normalize_menu(menu) when is_list(menu), do: menu
  defp normalize_menu(%{items: items}) when is_list(items), do: items
  defp normalize_menu(other), do: List.wrap(other)

  defmodule Memory do
    @moduledoc """
    In-memory `Vitro.Tray` GenServer for headless testing and development.
    """

    use GenServer

    @behaviour Vitro.Tray

    defstruct title: nil,
              symbol: nil,
              tooltip: nil,
              menu: [],
              on_click: nil,
              click_count: 0,
              subscribers: %{}

    ## Client API

    @doc """
    Starts a `Vitro.Tray.Memory` GenServer.

    Accepts `:name`, `:item` (a `Vitro.Tray.tray_item/1` map), or individual
    `:title`, `:symbol`, `:tooltip`, `:menu`, and `:on_click` options.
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

    @impl Vitro.Tray
    @spec set_title(GenServer.server(), String.t() | nil) :: :ok
    def set_title(server, title) when is_binary(title) or is_nil(title) do
      GenServer.call(server, {:set_title, title})
    end

    @impl Vitro.Tray
    @spec set_symbol(GenServer.server(), String.t() | nil) :: :ok
    def set_symbol(server, symbol) when is_binary(symbol) or is_nil(symbol) do
      GenServer.call(server, {:set_symbol, symbol})
    end

    @impl Vitro.Tray
    @spec set_menu(GenServer.server(), [map()] | map()) :: :ok
    def set_menu(server, menu) when is_list(menu) or is_map(menu) do
      GenServer.call(server, {:set_menu, menu})
    end

    @impl Vitro.Tray
    @spec get_state(GenServer.server()) :: map()
    def get_state(server) do
      GenServer.call(server, :get_state)
    end

    @doc """
    Simulates a user click on the tray item, notifying all subscribed processes
    with `{:tray_click, on_click}`.
    """
    @spec simulate_click(GenServer.server()) :: :ok
    def simulate_click(server) do
      GenServer.call(server, :simulate_click)
    end

    @impl Vitro.Tray
    @spec subscribe(GenServer.server(), pid()) :: :ok
    def subscribe(server, pid) when is_pid(pid) do
      GenServer.call(server, {:subscribe, pid})
    end

    ## Server Callbacks

    @impl GenServer
    def init(opts) do
      base =
        case Keyword.get(opts, :item) do
          %{} = item -> item
          nil -> Vitro.Tray.tray_item(opts)
        end

      {:ok,
       %__MODULE__{
         title: Keyword.get(opts, :title, Map.get(base, :title)),
         symbol: Keyword.get(opts, :symbol, Map.get(base, :symbol)),
         tooltip: Keyword.get(opts, :tooltip, Map.get(base, :tooltip)),
         menu: normalize_menu_opt(Keyword.get(opts, :menu, Map.get(base, :menu, []))),
         on_click: Keyword.get(opts, :on_click, Map.get(base, :on_click))
       }}
    end

    @impl GenServer
    def handle_call({:set_title, title}, _from, state) do
      {:reply, :ok, %{state | title: title}}
    end

    def handle_call({:set_symbol, symbol}, _from, state) do
      {:reply, :ok, %{state | symbol: symbol}}
    end

    def handle_call({:set_menu, menu}, _from, state) do
      {:reply, :ok, %{state | menu: normalize_menu_opt(menu)}}
    end

    def handle_call(:get_state, _from, state) do
      snapshot = %{
        title: state.title,
        symbol: state.symbol,
        tooltip: state.tooltip,
        menu: state.menu,
        on_click: state.on_click,
        click_count: state.click_count
      }

      {:reply, snapshot, state}
    end

    def handle_call(:simulate_click, _from, state) do
      if is_function(state.on_click, 0) do
        state.on_click.()
      end

      msg = {:tray_click, state.on_click}
      Enum.each(state.subscribers, fn {pid, _ref} -> send(pid, msg) end)

      {:reply, :ok, %{state | click_count: state.click_count + 1}}
    end

    def handle_call({:subscribe, pid}, _from, state) do
      if Map.has_key?(state.subscribers, pid) do
        {:reply, :ok, state}
      else
        ref = Process.monitor(pid)
        {:reply, :ok, %{state | subscribers: Map.put(state.subscribers, pid, ref)}}
      end
    end

    @impl GenServer
    def handle_info({:DOWN, ref, :process, pid, _reason}, state) do
      case Map.get(state.subscribers, pid) do
        ^ref -> {:noreply, %{state | subscribers: Map.delete(state.subscribers, pid)}}
        _ -> {:noreply, state}
      end
    end

    def handle_info(_msg, state), do: {:noreply, state}

    defp normalize_menu_opt(nil), do: []
    defp normalize_menu_opt(menu) when is_list(menu), do: menu
    defp normalize_menu_opt(%{items: items}) when is_list(items), do: items
  end
end
