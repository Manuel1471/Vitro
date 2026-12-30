defmodule Vitro.Driver.Platform do
  @moduledoc """
  Runtime host OS detection and driver auto-selection for Vitro.

  Maps the Erlang `:os.type/0` tuple or an explicit target atom to the
  appropriate `Vitro.Driver` implementation module.
  """

  @typedoc "Detected host operating system."
  @type os :: :macos | :linux | :windows | :unknown

  @typedoc "Supported Vitro driver target."
  @type target :: :macos | :linux | :windows | :ios | :android | :memory

  @supported_targets [:macos, :linux, :windows, :ios, :android, :memory]

  @doc """
  Detects the current host operating system via `:os.type/0`.
  """
  @spec current_os() :: os()
  def current_os do
    case :os.type() do
      {:unix, :darwin} -> :macos
      {:unix, :linux} -> :linux
      {:win32, _} -> :windows
      _other -> :unknown
    end
  end

  @doc """
  Returns the default `Vitro.Driver` module for the current host OS.

  Falls back to `Vitro.Driver.Memory` when running on an unrecognized OS.
  """
  @spec default_driver() :: module()
  def default_driver do
    case current_os() do
      :macos -> Vitro.Driver.MacOS
      :linux -> Vitro.Driver.Linux
      :windows -> Vitro.Driver.Windows
      :unknown -> Vitro.Driver.Memory
    end
  end

  @doc """
  Resolves the `Vitro.Driver` module for a target platform atom.
  """
  @spec driver_for(target() | term()) ::
          {:ok, module()} | {:error, {:unsupported_target, term()}}
  def driver_for(:macos), do: {:ok, Vitro.Driver.MacOS}
  def driver_for(:linux), do: {:ok, Vitro.Driver.Linux}
  def driver_for(:windows), do: {:ok, Vitro.Driver.Windows}
  def driver_for(:ios), do: {:ok, Vitro.Driver.IOS}
  def driver_for(:android), do: {:ok, Vitro.Driver.Android}
  def driver_for(:memory), do: {:ok, Vitro.Driver.Memory}
  def driver_for(target), do: {:error, {:unsupported_target, target}}

  @doc """
  Returns the ordered list of all supported driver target atoms.
  """
  @spec supported_targets() :: [target()]
  def supported_targets, do: @supported_targets
end
