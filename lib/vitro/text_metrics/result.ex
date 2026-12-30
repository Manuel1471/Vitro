defmodule Vitro.TextMetrics.Result do
  @moduledoc """
  Layout metrics produced by measuring a `Vitro.TextMetrics.Query`.
  """

  defstruct width: 0.0,
            height: 0.0,
            baseline: 0.0,
            line_count: 1

  @type t :: %__MODULE__{
          width: float(),
          height: float(),
          baseline: float(),
          line_count: pos_integer()
        }
end
