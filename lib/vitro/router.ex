defmodule Vitro.Router do
  @moduledoc """
  Immutable navigation stack for Vitro applications.

  Maintains a non-empty stack of `%{path: atom() | String.t(), params: map()}`
  entries with safe root-guarded `pop/1` semantics.
  """

  defstruct stack: []

  @typedoc "A single route entry on the navigation stack."
  @type route :: %{path: atom() | String.t(), params: map()}

  @typedoc "Router state holding the navigation stack (head is current route)."
  @type t :: %__MODULE__{stack: [route()]}

  @doc """
  Creates a new `%Vitro.Router{}` with an initial root route.
  """
  @spec new(atom() | String.t(), map() | keyword()) :: t()
  def new(initial_path, params \\ %{}) do
    %__MODULE__{stack: [build_route(initial_path, params)]}
  end

  @doc """
  Returns the current (top) route on the stack.
  """
  @spec current(t()) :: route()
  def current(%__MODULE__{stack: [top | _rest]}), do: top

  @doc """
  Pushes a new route onto the navigation stack.
  """
  @spec push(t(), atom() | String.t(), map() | keyword()) :: t()
  def push(%__MODULE__{stack: stack} = router, path, params \\ %{}) do
    %{router | stack: [build_route(path, params) | stack]}
  end

  @doc """
  Pops the current route from the stack, never popping below the root route.
  """
  @spec pop(t()) :: t()
  def pop(%__MODULE__{stack: [_root]} = router), do: router
  def pop(%__MODULE__{stack: [_top | rest]} = router), do: %{router | stack: rest}

  @doc """
  Replaces the current route without changing stack depth.
  """
  @spec replace(t(), atom() | String.t(), map() | keyword()) :: t()
  def replace(%__MODULE__{stack: [_top | rest]} = router, path, params \\ %{}) do
    %{router | stack: [build_route(path, params) | rest]}
  end

  @doc """
  Returns `true` if there is more than one route on the stack.
  """
  @spec can_pop?(t()) :: boolean()
  def can_pop?(%__MODULE__{stack: [_root]}), do: false
  def can_pop?(%__MODULE__{stack: [_ | _]}), do: true
  def can_pop?(%__MODULE__{stack: []}), do: false

  @doc """
  Returns the number of routes currently on the stack.
  """
  @spec depth(t()) :: non_neg_integer()
  def depth(%__MODULE__{stack: stack}), do: length(stack)

  defp build_route(path, params) when is_map(params) do
    %{path: path, params: params}
  end

  defp build_route(path, params) when is_list(params) do
    %{path: path, params: Map.new(params)}
  end
end
