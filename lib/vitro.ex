defmodule Vitro do
  @moduledoc """
  Vitro is a lightweight, pure-Elixir cross-platform UI library.
  """

  @version "0.1.0"
  @protocol_version 1

  @doc """
  Returns the current Vitro library version string.
  """
  @spec version() :: String.t()
  def version, do: @version

  @doc """
  Returns the Vitro binary wire protocol version.
  """
  @spec protocol_version() :: pos_integer()
  def protocol_version, do: @protocol_version
end
