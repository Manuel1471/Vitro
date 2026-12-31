defmodule Vitro.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/Manuel1471/Vitro"

  def project do
    [
      app: :vitro,
      name: "Vitro",
      description:
        "Cross-platform native desktop and mobile UI framework for Elixir and the BEAM with zero external dependencies.",
      version: @version,
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      source_url: @source_url,
      homepage_url: @source_url,
      deps: deps(),
      package: package(),
      docs: docs(),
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

  defp package do
    [
      licenses: ["GPL-3.0-or-later"],
      files:
        ~w(lib c_src docs mix.exs README.md LICENSE CHANGELOG.md CONTRIBUTING.md .formatter.exs),
      links: %{
        "GitHub" => @source_url,
        "Changelog" => "#{@source_url}/blob/main/CHANGELOG.md"
      }
    ]
  end

  defp docs do
    [
      main: "readme",
      source_ref: "v#{@version}",
      source_url: @source_url,
      extras:
        ([
           "README.md",
           "CHANGELOG.md",
           "CONTRIBUTING.md",
           "docs/architecture.md",
           "docs/guides/native_plugins.md"
         ] ++
           Enum.sort(Path.wildcard("docs/guides/*.md")) ++
           Enum.sort(Path.wildcard("docs/spec/*.md")))
        |> Enum.uniq(),
      groups_for_modules: [
        "Core & UI DSL": [
          Vitro,
          Vitro.App,
          Vitro.Component,
          Vitro.Node,
          Vitro.Primitive,
          Vitro.UI,
          Vitro.Widgets,
          Vitro.Widgets.Advanced,
          Vitro.Canvas,
          Vitro.Theme,
          Vitro.Form,
          Vitro.Router,
          Vitro.VirtualList,
          Vitro.Animation,
          Vitro.Animation.Tween,
          Vitro.Animation.Spring,
          Vitro.Accessibility
        ],
        "Runtime & State": [
          Vitro.Application,
          Vitro.Runtime,
          Vitro.Runtime.ComponentServer,
          Vitro.Store,
          Vitro.Async,
          Vitro.PubSub,
          Vitro.WindowManager,
          Vitro.HotReload,
          Vitro.Telemetry
        ],
        "Reconciler, Layout & Protocol": [
          Vitro.Reconciler,
          Vitro.Reconciler.State,
          Vitro.Layout,
          Vitro.Layout.State,
          Vitro.Layout.Box,
          Vitro.Layout.Style,
          Vitro.Protocol,
          Vitro.Protocol.Event
        ],
        "Text Metrics": [
          Vitro.TextMetrics,
          Vitro.TextMetrics.Cache,
          Vitro.TextMetrics.Cache.Handle,
          Vitro.TextMetrics.Measurer,
          Vitro.TextMetrics.MonospaceMeasurer,
          Vitro.TextMetrics.Query,
          Vitro.TextMetrics.Result
        ],
        "Drivers & Platform": [
          Vitro.Driver,
          Vitro.Driver.Platform,
          Vitro.Driver.Memory,
          Vitro.Driver.MacOS,
          Vitro.Driver.MacOS.NIF,
          Vitro.Driver.Linux,
          Vitro.Driver.Windows,
          Vitro.Driver.IOS,
          Vitro.Driver.IOSSimulator,
          Vitro.Driver.Android
        ],
        "Desktop, Auth & Packaging": [
          Vitro.Desktop,
          Vitro.Desktop.Clipboard,
          Vitro.Desktop.Clipboard.Memory,
          Vitro.Desktop.Clipboard.MacOS,
          Vitro.Desktop.Dialogs,
          Vitro.Desktop.Dialogs.Memory,
          Vitro.Desktop.Dialogs.MacOS,
          Vitro.Tray,
          Vitro.Tray.Memory,
          Vitro.Auth,
          Vitro.Auth.Browser,
          Vitro.Auth.Browser.System,
          Vitro.Auth.Browser.Memory,
          Vitro.Packager,
          Vitro.Packager.Config,
          Vitro.Precompiled
        ],
        Mobile: [
          Vitro.Mobile.Bridge,
          Vitro.Mobile.Bridge.Memory,
          Vitro.Mobile.Gesture,
          Vitro.Mobile.Lifecycle,
          Vitro.Mobile.Packager,
          Vitro.Mobile.Packager.Config
        ],
        DevTools: [
          Vitro.DevTools.Inspector,
          Vitro.DevTools.Overlay,
          Vitro.DevTools.Profiler
        ],
        "Native Plugins & Channels": [
          Vitro.Channel,
          Vitro.Channel.Codec,
          Vitro.Channel.Transport,
          Vitro.Channel.Transport.Memory,
          Vitro.Plugin,
          Vitro.Plugins.Haptics,
          Vitro.Plugins.SecureStorage,
          Vitro.Plugins.Biometrics,
          Vitro.Plugins.Share,
          Vitro.Plugins.DeviceInfo
        ],
        "Mix Tasks": [
          Mix.Tasks.Vitro.Build,
          Mix.Tasks.Vitro.CompileNative,
          Mix.Tasks.Vitro.Ios,
          Mix.Tasks.Vitro.Mobile,
          Mix.Tasks.Vitro.New,
          Mix.Tasks.Vitro.Run,
          Mix.Tasks.Vitro.Setup
        ]
      ]
    ]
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
