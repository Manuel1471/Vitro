defmodule Vitro.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :vitro,
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      releases: releases()
    ]
  end

  def application do
    [
      mod: {Vitro.Application, []},
      extra_applications: [:logger]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  # Keep runtime and compile dependencies at zero so Vitro compiles offline without Hex.
  # Optional dev/test tools such as :benchee, :credo, and :dialyxir can be added here when Hex is enabled.
  defp deps do
    []
  end

  defp releases do
    [
      vitro: [
        include_executables_for: [:unix],
        strip_beams: true
      ]
    ]
  end
end
