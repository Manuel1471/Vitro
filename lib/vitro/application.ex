defmodule Vitro.Application do
  @moduledoc """
  OTP Application callback for Vitro.
  """

  use Application

  @impl true
  @spec start(Application.start_type(), term()) :: Supervisor.on_start()
  def start(_type, _args) do
    children = []

    opts = [strategy: :one_for_one, name: Vitro.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
