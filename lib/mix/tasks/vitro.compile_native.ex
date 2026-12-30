defmodule Mix.Tasks.Vitro.CompileNative do
  @moduledoc """
  Compiles Vitro's native macOS NIF (`priv/vitro_macos_nif.so`) and AppKit host
  executable (`priv/vitro_macos_host`) by running `make -C c_src all`.

  ## Usage

      mix vitro.compile_native
  """

  use Mix.Task

  @shortdoc "Compiles Vitro native macOS NIF and host binary"

  @impl Mix.Task
  def run(_args) do
    unless File.dir?("c_src") do
      Mix.raise("Missing c_src directory in #{File.cwd!()}")
    end

    {_output, status} =
      System.cmd("make", ["-C", "c_src", "all"],
        into: IO.stream(:stdio, :line),
        stderr_to_stdout: true
      )

    if status != 0 do
      Mix.raise(
        "Failed to compile Vitro native artifacts (`make -C c_src all` exited with #{status})"
      )
    end

    :ok
  end
end
