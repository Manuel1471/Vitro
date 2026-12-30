defmodule Vitro.Driver do
  @moduledoc """
  Behaviour for Vitro rendering and event-bridge drivers.

  A driver receives encoded mutation batches produced by `Vitro.Protocol`,
  evaluates text measurement batches, and forwards incoming UI events to
  subscribed processes as `{:vitro_event, %Vitro.Protocol.Event{}}`.
  """

  @doc """
  Applies an encoded `Vitro.Protocol` mutation batch to the driver.
  """
  @callback apply_batch(driver :: GenServer.server(), batch :: iodata()) ::
              :ok | {:error, term()}

  @doc """
  Measures a batch of `Vitro.TextMetrics.Query` structs using the driver's
  configured text measurer or cache.
  """
  @callback measure_text(
              driver :: GenServer.server(),
              queries :: [Vitro.TextMetrics.Query.t()]
            ) :: {:ok, [Vitro.TextMetrics.Result.t()]} | {:error, term()}

  @doc """
  Subscribes `pid` to receive `{:vitro_event, %Vitro.Protocol.Event{}}` messages.
  """
  @callback subscribe(driver :: GenServer.server(), pid :: pid()) :: :ok
end
