defmodule VitroShowcaseApp.ResilientWorker do
  @moduledoc """
  Supervised `Vitro.Component` embedded in `VitroShowcaseApp`'s OTP Fault-Tolerance Lab.

  Runs inside its own `Vitro.Runtime.ComponentServer` under `DynamicSupervisor`.
  Triggering `:kill_component` intentionally terminates the worker process so the
  viewer can watch OTP restart and heal the subtree live without disturbing the
  surrounding application window or state.
  """

  use Vitro.Component

  import Vitro.UI

  alias Vitro.Theme
  alias Vitro.Widgets

  @impl true
  def init(props) do
    %{
      count: Map.get(props, :initial_count, 0),
      status: "Healthy • Supervised",
      worker_pid: inspect(self())
    }
  end

  @impl true
  def render(state, props) do
    theme = Map.get(props, :theme, Theme.dark())
    recoveries = Map.get(props, :recoveries, 0)
    accent_soft = Map.get(props, :accent_soft, {:rgba, 56, 189, 248, 36})
    mobile? = Map.get(props, :mobile?, false)

    Widgets.card(
      [
        key: :resilient_worker_card,
        padding: 16.0,
        gap: 10.0,
        flex_shrink: 0.0,
        theme: theme
      ],
      [
        row(
          [
            key: :worker_header,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            row([key: :worker_title_row, align: :center, gap: 8.0, flex_shrink: 0.0], [
              image(
                key: :worker_symbol,
                symbol: "bolt.shield.fill",
                symbol_color: Theme.color(theme, :primary),
                width: 18.0,
                height: 18.0
              ),
              text("ResilientWorker",
                key: :worker_title,
                font_size: Theme.font_size(theme, :lg),
                font_weight: :bold,
                color: Theme.color(theme, :text),
                flex_shrink: 0.0,
                max_lines: 1,
                text_overflow: :ellipsis
              )
            ]),
            Widgets.badge("SUPERVISED",
              key: :worker_sup_badge,
              variant: :success,
              flex_shrink: 0.0,
              theme: theme
            )
          ]
        ),
        row([key: :worker_meta_row, align: :center, gap: 8.0, flex_shrink: 0.0], [
          box(
            [
              key: :worker_pid_pill,
              padding: {3.0, 8.0},
              border_radius: 6.0,
              flex_shrink: 0.0,
              background_color: accent_soft
            ],
            [
              text("PID #{state.worker_pid}",
                key: :worker_pid_text,
                font_family: "monospace",
                font_size: 11.0,
                flex_shrink: 0.0,
                color: Theme.color(theme, :primary)
              )
            ]
          ),
          text("Recoveries: #{recoveries}",
            key: :worker_recoveries_text,
            font_size: 12.0,
            font_weight: :semibold,
            tabular_nums: true,
            flex_shrink: 0.0,
            color:
              if(recoveries > 0,
                do: Theme.color(theme, :warning),
                else: Theme.color(theme, :text_muted)
              )
          )
        ]),
        row(
          [
            key: :worker_counter_row,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            text(state.status,
              key: :worker_status_text,
              font_size: 13.0,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text_muted)
            ),
            text("Count: #{state.count}",
              key: :worker_count_text,
              font_size: 18.0,
              font_weight: :bold,
              tabular_nums: true,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text)
            )
          ]
        ),
        row([key: :worker_actions, gap: 8.0, align: :center, flex_shrink: 0.0], [
          Widgets.button("+1 Worker",
            key: :worker_inc_btn,
            variant: :primary,
            padding: if(mobile?, do: {7.0, 12.0}, else: {8.0, 16.0}),
            flex_shrink: 0.0,
            animate_ms: 120,
            on_click: :inc_worker,
            theme: theme
          ),
          Widgets.button("Reset",
            key: :worker_reset_btn,
            variant: :secondary,
            padding: if(mobile?, do: {7.0, 12.0}, else: {8.0, 16.0}),
            flex_shrink: 0.0,
            animate_ms: 120,
            on_click: :reset_worker,
            theme: theme
          ),
          Widgets.button(
            if(mobile?, do: "Kill (Test OTP)", else: "Kill Component (Test OTP)"),
            key: :kill_component_btn,
            variant: :danger,
            padding: if(mobile?, do: {7.0, 12.0}, else: {8.0, 16.0}),
            flex_shrink: 0.0,
            animate_ms: 120,
            on_click: :kill_component,
            theme: theme
          )
        ])
      ]
    )
  end

  @impl true
  def handle_event(:inc_worker, _event, state) do
    %{state | count: state.count + 1}
  end

  def handle_event(:reset_worker, _event, state) do
    %{state | count: 0}
  end

  def handle_event(:kill_component, _event, _state) do
    Process.exit(self(), :kill)
  end

  def handle_event(_tag, _event, state), do: state
end

defmodule VitroShowcaseApp do
  @moduledoc """
  Responsive Desktop & Mobile showcase application for Vitro.

  Proves Vitro's visual craft, 2D GPU Canvas, O(1) 100k-row virtualization,
  validated forms, OTP component fault tolerance, and DETS persistence across:

    * Desktop (macOS/Linux/Windows, e.g. `1120x720`)
    * Mobile (iPhone 17 Pro `402x874`)

  Run on Desktop:

      mix vitro.run examples/vitro_showcase.exs --hot-reload --width 1120 --height 720

  Run on iOS Simulator:

      mix vitro.ios examples/vitro_showcase.exs
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Accessibility
  alias Vitro.Async
  alias Vitro.Canvas
  alias Vitro.Channel
  alias Vitro.Channel.Transport
  alias Vitro.DevTools.Overlay
  alias Vitro.DevTools.Profiler
  alias Vitro.Form
  alias Vitro.Plugins.Biometrics
  alias Vitro.Plugins.DeviceInfo
  alias Vitro.Plugins.Haptics
  alias Vitro.Plugins.SecureStorage
  alias Vitro.Plugins.Share
  alias Vitro.Store
  alias Vitro.Telemetry
  alias Vitro.Theme
  alias Vitro.Widgets
  alias Vitro.Widgets.Advanced

  @mobile_breakpoint 600.0
  @total_rows 100_000
  @history_limit 30
  @scratchpad_key :showcase_scratchpad
  @stress_counts [25, 75, 150]
  @stress_burst_total 500

  @tabs [
    {:live, "Live", "Live Telemetry", "waveform.path.ecg"},
    {:data, "100k", "100k Dataset", "tablecells"},
    {:form, "Form", "Forms & Controls", "slider.horizontal.3"},
    {:otp, "OTP", "OTP & Store", "bolt.shield.fill"},
    {:stress, "60fps", "60 FPS Stress Lab", "flame.fill"}
  ]

  @accent_presets [
    {:rgba, 56, 189, 248, 255},
    {:rgba, 59, 130, 246, 255},
    {:rgba, 168, 85, 247, 255},
    {:rgba, 34, 197, 94, 255},
    {:rgba, 249, 115, 22, 255},
    {:rgba, 239, 68, 68, 255}
  ]

  @services {
    "auth-gateway",
    "beam-router",
    "canvas-gpu",
    "dets-vault",
    "edge-proxy",
    "flex-layout",
    "grpc-bridge",
    "hot-reload",
    "ios-uikit",
    "metrics-agg",
    "otp-sup",
    "pubsub-bus"
  }

  @email_regex ~r/^[^\s@]+@[^\s@]+\.[^\s@]+$/

  ## Vitro.App Callbacks

  @impl true
  def init(opts) do
    viewport = normalize_viewport(Keyword.get(opts, :viewport, {1120.0, 720.0}))
    auto_refresh = Keyword.get(opts, :auto_refresh, true)

    active_tab =
      case Keyword.fetch(opts, :active_tab) do
        {:ok, tab} when tab in [:live, :data, :form, :otp, :stress] -> tab
        _ -> parse_env_tab(System.get_env("VITRO_SHOWCASE_TAB"))
      end

    devtools_open =
      case Keyword.fetch(opts, :devtools_open) do
        {:ok, flag} when is_boolean(flag) -> flag
        _ -> System.get_env("VITRO_SHOWCASE_DEVTOOLS") == "1"
      end

    store_path =
      Keyword.get_lazy(opts, :store_path, fn ->
        Path.join(System.user_home!(), ".vitro_showcase.dets")
      end)

    store = start_store(store_path)

    scratchpad =
      case Store.get(store, @scratchpad_key, :missing) do
        text when is_binary(text) ->
          text

        _ ->
          default_text = "Vitro.Store persists ETS + DETS state across restarts."
          persist_scratchpad(store, default_text)
          default_text
      end

    profiler_ets = :ets.new(:vitro_showcase_profiler, [:set, :public])
    :ets.insert(profiler_ets, {:profiler, Profiler.new(120)})

    :ets.insert(
      profiler_ets,
      {:latest_frame, %{total_us: 0, reconcile_us: 0, layout_us: 0, encode_us: 0, driver_us: 0}}
    )

    handler_id = attach_telemetry(self(), profiler_ets)

    if auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    stress_running = active_tab == :stress and auto_refresh

    stress_timer_ref =
      if stress_running do
        Process.send_after(self(), :stress_tick, 16)
      else
        nil
      end

    beam = sample_beam()
    ram_history = seed_ram_history(beam.ram_mb, @history_limit)

    form =
      Form.new(
        %{
          name: "Jose Valim",
          email: "jose@vitro.dev",
          notes: "Pure Elixir Native UI"
        },
        %{
          name: [:required, {:min_length, 3}],
          email: [:required, {:format, @email_regex}],
          notes: [{:min_length, 5}]
        }
      )

    selected_date = ~D[2026-12-30]

    app_name =
      case Keyword.get(opts, :app_name) do
        name when is_binary(name) and name != "" -> name
        _ -> "Vitro Showcase"
      end

    app_icon =
      case Keyword.get(opts, :app_icon) do
        icon when is_binary(icon) and icon != "" -> icon
        _ -> "default"
      end

    {plugin_transport, plugin_channel} = start_plugin_channel()

    %{
      viewport: viewport,
      active_tab: active_tab,
      app_name: app_name,
      app_icon: app_icon,
      theme_mode: :dark,
      accent_color: hd(@accent_presets),
      devtools_open: devtools_open,
      profiler_ets: profiler_ets,
      telemetry_handler_id: handler_id,
      auto_refresh: auto_refresh,
      # Tab 1: Live Canvas + BEAM Telemetry
      beam: beam,
      ram_history: ram_history,
      gc_count: 0,
      last_gc_kb: 0.0,
      # Tab 2: 100k Virtualized DataTable
      data_search: "",
      data_sort_by: :id,
      data_sort_dir: :asc,
      data_scroll_y: 0.0,
      data_selected_idx: 0,
      filtered_indices: :all,
      # Tab 3: Validated Form + DatePicker + ColorPicker + RichText
      form: form,
      form_submitted: nil,
      selected_date: selected_date,
      calendar_year: selected_date.year,
      calendar_month: selected_date.month,
      rich_link_clicks: 0,
      # Tab 4: OTP Fault-Tolerance & Persistence Lab
      crash_recoveries: 0,
      last_recovery_msg: "Worker healthy • 0 restarts",
      store: store,
      store_path: store_path,
      scratchpad: scratchpad,
      scratchpad_status: "Synced with Vitro.Store",
      plugin_transport: plugin_transport,
      plugin_channel: plugin_channel,
      plugin_log: "Ready — tap any plugin",
      plugin_calls: 0,
      vault_status: "Empty",
      # Tab 5: 60 FPS GPU Stress Lab
      stress_running: stress_running,
      stress_timer_ref: stress_timer_ref,
      stress_particle_count: 75,
      stress_particles: generate_particles(75),
      stress_phase: 0.0,
      stress_frame: 0,
      async_runner: nil,
      async_burst_id: 0,
      async_total: 0,
      async_completed: 0,
      async_running?: false,
      async_elapsed_ms: 0.0
    }
  end

  @impl true
  def render(state) do
    {theme, accent_soft} = build_theme(state.theme_mode, state.accent_color)
    {vw, _vh} = state.viewport
    mobile? = vw < @mobile_breakpoint

    devtools_nodes =
      if state.devtools_open do
        [
          Overlay.render(
            key: :showcase_devtools_overlay,
            profiler: read_profiler(state.profiler_ets),
            on_close: :toggle_devtools,
            mode: :floating,
            top: if(mobile?, do: 62.0, else: 12.0),
            right: 12.0,
            width: if(mobile?, do: min(350.0, vw - 24.0), else: 340.0),
            theme: theme
          )
        ]
      else
        []
      end

    body_children =
      if mobile? do
        [render_mobile_shell(state, theme, accent_soft) | devtools_nodes]
      else
        [render_desktop_shell(state, theme, accent_soft) | devtools_nodes]
      end

    display_name = display_app_name(state.app_name)
    effective_icon = effective_app_icon(state.app_icon)

    window(
      [
        key: :showcase_window,
        title: "#{display_name} — Pure Elixir Native UI",
        app_name: display_name,
        app_icon: effective_icon,
        min_width: 320.0,
        min_height: 480.0,
        direction: :column,
        align: :stretch,
        background_color: Theme.color(theme, :background),
        on_resize: :window_resize
      ],
      body_children
    )
  end

  ## Responsive Desktop & Mobile Shells

  defp render_desktop_shell(state, theme, accent_soft) do
    {vw, vh} = state.viewport

    row(
      [
        key: :desktop_shell,
        flex_grow: 1.0,
        align: :stretch,
        background_color: Theme.color(theme, :background)
      ],
      [
        render_desktop_sidebar(state, theme, accent_soft),
        Widgets.divider(key: :desktop_sidebar_divider, orientation: :vertical, theme: theme),
        column(
          [
            key: :desktop_workspace,
            flex_grow: 1.0,
            padding: 16.0,
            gap: 12.0,
            background_color: Theme.color(theme, :background)
          ],
          [
            render_desktop_header(state, theme, vw, vh),
            render_tab_body(state, theme, accent_soft, false)
          ]
        )
      ]
    )
  end

  defp render_desktop_sidebar(state, theme, accent_soft) do
    secondary = secondary_gradient_stop(state.accent_color)
    brand_gradient = Canvas.gradient(135, [state.accent_color, secondary])

    column(
      [
        key: :desktop_sidebar,
        width: 224.0,
        flex_shrink: 0.0,
        padding: 16.0,
        gap: 14.0,
        vibrancy: "sidebar",
        background_color: Theme.color(theme, :surface)
      ],
      [
        row([key: :brand_header, align: :center, gap: 10.0, flex_shrink: 0.0], [
          box(
            [
              key: :brand_badge,
              width: 36.0,
              height: 36.0,
              padding: 0.0,
              border_radius: 10.0,
              align: :center,
              justify: :center,
              flex_shrink: 0.0,
              background_gradient: brand_gradient
            ],
            [
              text("V",
                key: :brand_letter,
                width: 36.0,
                font_size: 20.0,
                font_weight: :bold,
                align: :center,
                color: Theme.color(theme, :primary_text)
              )
            ]
          ),
          column([key: :brand_titles, gap: 2.0, flex_grow: 1.0, flex_shrink: 0.0], [
            text(display_app_name(state.app_name),
              key: :brand_title,
              font_size: 15.0,
              font_weight: :bold,
              color: Theme.color(theme, :text),
              max_lines: 1,
              text_overflow: :ellipsis
            ),
            text("Elixir + OTP Native",
              key: :brand_subtitle,
              font_size: 11.0,
              color: Theme.color(theme, :primary),
              max_lines: 1,
              text_overflow: :ellipsis
            )
          ])
        ]),
        Widgets.divider(key: :sidebar_top_divider, theme: theme),
        text("EXPLORE",
          key: :sidebar_nav_heading,
          font_size: 10.0,
          font_weight: :semibold,
          letter_spacing: 0.8,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text_muted)
        ),
        column(
          [key: :sidebar_nav_items, gap: 6.0, width: {:percent, 100.0}, flex_shrink: 0.0],
          Enum.map(@tabs, fn {id, _short, label, symbol} ->
            active? = state.active_tab == id
            fg = if active?, do: Theme.color(theme, :text), else: Theme.color(theme, :text_muted)
            icon_color = if active?, do: Theme.color(theme, :primary), else: fg

            row(
              [
                key: {:nav_item, id},
                width: {:percent, 100.0},
                height: 38.0,
                padding: {0.0, 10.0},
                gap: 10.0,
                align: :center,
                flex_shrink: 0.0,
                border_radius: 10.0,
                border_width: if(active?, do: 1.0, else: 0.0),
                border_color:
                  if(active?, do: Theme.color(theme, :primary), else: {:rgba, 0, 0, 0, 0}),
                background_color: if(active?, do: accent_soft, else: {:rgba, 0, 0, 0, 0}),
                a11y_role: :button,
                a11y_label: label,
                on_click: {:select_tab, id}
              ],
              [
                image(
                  key: {:nav_symbol, id},
                  symbol: symbol,
                  symbol_color: icon_color,
                  width: 16.0,
                  height: 16.0
                ),
                text(label,
                  key: {:nav_label, id},
                  flex_grow: 1.0,
                  flex_shrink: 0.0,
                  font_size: 13.0,
                  font_weight: if(active?, do: :semibold, else: :regular),
                  color: fg,
                  max_lines: 1,
                  text_overflow: :ellipsis
                )
              ]
            )
          end)
        ),
        spacer(key: :sidebar_spacer),
        Widgets.divider(key: :sidebar_bottom_divider, theme: theme),
        column([key: :sidebar_theme_box, gap: 8.0, width: {:percent, 100.0}, flex_shrink: 0.0], [
          row(
            [
              key: :sidebar_theme_hdr,
              width: {:percent, 100.0},
              align: :center,
              justify: :space_between,
              gap: 8.0,
              flex_shrink: 0.0
            ],
            [
              text("Accent",
                key: :sidebar_accent_label,
                font_size: 11.0,
                font_weight: :semibold,
                min_width: 48.0,
                flex_shrink: 0.0,
                color: Theme.color(theme, :text_muted)
              ),
              Widgets.switch(state.theme_mode == :dark,
                key: :sidebar_dark_switch,
                label: "Dark",
                min_width: 88.0,
                flex_shrink: 0.0,
                on_change: :toggle_theme_mode,
                theme: theme
              )
            ]
          ),
          row(
            [key: :sidebar_accent_swatches, gap: 6.0, align: :center, flex_shrink: 0.0],
            @accent_presets
            |> Enum.with_index()
            |> Enum.map(fn {rgba, idx} ->
              selected? = rgba == state.accent_color

              box(
                key: {:sidebar_swatch, idx},
                width: 22.0,
                height: 22.0,
                flex_shrink: 0.0,
                border_radius: 11.0,
                background_color: rgba,
                border_width: if(selected?, do: 2.0, else: 1.0),
                border_color:
                  if(selected?, do: Theme.color(theme, :text), else: Theme.color(theme, :border)),
                on_click: {:select_accent, rgba}
              )
            end)
          )
        ]),
        Widgets.button(
          if(state.devtools_open, do: "Hide DevTools", else: "DevTools"),
          key: :devtools_toggle_btn,
          variant: if(state.devtools_open, do: :primary, else: :secondary),
          width: {:percent, 100.0},
          padding: {8.0, 16.0},
          flex_shrink: 0.0,
          animate_ms: 120,
          a11y_role: :button,
          a11y_label: if(state.devtools_open, do: "Hide DevTools", else: "DevTools"),
          on_click: :toggle_devtools,
          theme: theme
        )
      ]
    )
  end

  defp render_desktop_header(state, theme, vw, vh) do
    {_id, _short, title, _symbol} =
      Enum.find(@tabs, fn {id, _, _, _} -> id == state.active_tab end)

    row(
      [
        key: :desktop_header,
        align: :center,
        justify: :space_between,
        gap: 12.0,
        flex_shrink: 0.0
      ],
      [
        column([key: :desktop_header_titles, gap: 2.0, flex_shrink: 0.0], [
          text(title,
            key: :desktop_header_title,
            font_size: 22.0,
            font_weight: :bold,
            flex_shrink: 0.0,
            color: Theme.color(theme, :text),
            max_lines: 1
          ),
          text("Zero external deps • Pure Elixir + Native Driver",
            key: :desktop_header_sub,
            font_size: 12.0,
            min_width: 340.0,
            flex_shrink: 0.0,
            color: Theme.color(theme, :text_muted),
            max_lines: 1
          )
        ]),
        row([key: :desktop_header_badges, align: :center, gap: 8.0, flex_shrink: 0.0], [
          Widgets.badge("#{round(vw)}×#{round(vh)} Desktop",
            key: :viewport_badge,
            variant: :secondary,
            flex_shrink: 0.0,
            theme: theme
          ),
          Widgets.badge("OTP #{state.beam.otp_release}",
            key: :otp_badge,
            variant: :primary,
            flex_shrink: 0.0,
            theme: theme
          )
        ])
      ]
    )
  end

  defp render_mobile_shell(state, theme, accent_soft) do
    {vw, _vh} = state.viewport
    secondary = secondary_gradient_stop(state.accent_color)
    brand_gradient = Canvas.gradient(135, [state.accent_color, secondary])

    column(
      [
        key: :mobile_shell,
        flex_grow: 1.0,
        padding: {62.0, 14.0, 28.0, 14.0},
        gap: 10.0,
        background_color: Theme.color(theme, :background)
      ],
      [
        row(
          [
            key: :mobile_header,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            row([key: :mobile_brand, align: :center, gap: 8.0, flex_shrink: 0.0], [
              box(
                [
                  key: :mobile_brand_badge,
                  width: 30.0,
                  height: 30.0,
                  padding: 0.0,
                  flex_shrink: 0.0,
                  border_radius: 8.0,
                  align: :center,
                  justify: :center,
                  background_gradient: brand_gradient
                ],
                [
                  text("V",
                    key: :mobile_brand_letter,
                    width: 30.0,
                    font_size: 16.0,
                    font_weight: :bold,
                    align: :center,
                    color: Theme.color(theme, :primary_text)
                  )
                ]
              ),
              column([key: :mobile_titles, gap: 1.0, flex_shrink: 0.0], [
                text(display_app_name(state.app_name),
                  key: :mobile_title,
                  font_size: 17.0,
                  font_weight: :bold,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text),
                  max_lines: 1
                ),
                text("#{round(vw)}px Mobile • OTP #{state.beam.otp_release}",
                  key: :mobile_sub,
                  font_size: 11.0,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text_muted),
                  max_lines: 1
                )
              ])
            ]),
            row([key: :mobile_header_actions, align: :center, gap: 6.0, flex_shrink: 0.0], [
              box(
                [
                  key: :mobile_theme_btn,
                  width: 34.0,
                  height: 28.0,
                  flex_shrink: 0.0,
                  align: :center,
                  justify: :center,
                  border_radius: 6.0,
                  background_color: Theme.color(theme, :surface_alt),
                  border_width: 1.0,
                  border_color: Theme.color(theme, :border),
                  on_click: :toggle_theme_mode,
                  a11y_role: :button,
                  a11y_label: "Toggle Theme"
                ],
                [
                  image(
                    key: :mobile_theme_icon,
                    symbol: if(state.theme_mode == :dark, do: "sun.max.fill", else: "moon.fill"),
                    symbol_color: Theme.color(theme, :primary),
                    width: 15.0,
                    height: 15.0
                  )
                ]
              ),
              Widgets.button("Dev",
                key: :mobile_devtools_btn,
                variant: if(state.devtools_open, do: :primary, else: :secondary),
                min_width: 44.0,
                min_height: 28.0,
                padding: {4.0, 10.0},
                flex_shrink: 0.0,
                animate_ms: 120,
                on_click: :toggle_devtools,
                theme: theme
              )
            ])
          ]
        ),
        render_mobile_content(state, theme, accent_soft, vw),
        render_mobile_pill_bar(state, theme)
      ]
    )
  end

  defp render_mobile_content(%{active_tab: :data} = state, theme, accent_soft, _vw) do
    render_tab_body(state, theme, accent_soft, true)
  end

  defp render_mobile_content(state, theme, accent_soft, vw) do
    content_w = max(280.0, vw - 28.0)

    scroll_view(
      [
        key: {:mobile_scroll, state.active_tab},
        flex_grow: 1.0,
        direction: :column,
        gap: 12.0,
        padding: {0.0, 0.0, 36.0, 0.0},
        content_width: content_w,
        content_height: mobile_content_height(state.active_tab),
        show_scrollbars: true,
        clip: true
      ],
      [render_tab_body(state, theme, accent_soft, true)]
    )
  end

  defp render_mobile_pill_bar(state, theme) do
    row(
      [
        key: :mobile_tab_bar,
        height: 54.0,
        padding: 4.0,
        gap: 4.0,
        align: :center,
        flex_shrink: 0.0,
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: 27.0,
        shadow_opacity: 0.22,
        shadow_radius: 10.0,
        shadow_offset_y: 3.0
      ],
      Enum.map(@tabs, fn {id, short_label, full_label, symbol} ->
        active? = state.active_tab == id

        fg =
          if(active?,
            do: Theme.color(theme, :primary_text),
            else: Theme.color(theme, :text_muted)
          )

        row(
          [
            key: {:mobile_pill, id},
            flex_grow: 1.0,
            height: 46.0,
            gap: 4.0,
            border_radius: 23.0,
            align: :center,
            justify: :center,
            background_color:
              if(active?, do: Theme.color(theme, :primary), else: {:rgba, 0, 0, 0, 0}),
            a11y_role: :button,
            a11y_label: full_label,
            on_click: {:select_tab, id}
          ],
          [
            image(
              key: {:mobile_pill_icon, id},
              symbol: symbol,
              symbol_color: fg,
              width: 13.0,
              height: 13.0
            ),
            text(short_label,
              key: {:mobile_pill_label, id},
              font_size: 12.0,
              font_weight: if(active?, do: :bold, else: :medium),
              flex_shrink: 0.0,
              color: fg,
              max_lines: 1
            )
          ]
        )
      end)
    )
  end

  ## Tab 1: Live GPU 2D Canvas + BEAM Telemetry

  defp render_tab_body(%{active_tab: :live} = state, theme, accent_soft, mobile?) do
    {vw, _vh} = state.viewport
    snap = state.beam

    canvas_w =
      if mobile? do
        max(260.0, vw - 60.0)
      else
        max(420.0, min(820.0, vw - 296.0))
      end

    canvas_h = if(mobile?, do: 150.0, else: 184.0)
    canvas_bin = build_ram_sparkline(state.ram_history, canvas_w, canvas_h, theme)
    bar_w = if(mobile?, do: max(220.0, vw - 64.0), else: max(280.0, vw - 304.0))

    column(
      [key: :live_tab, flex_grow: 1.0, flex_shrink: if(mobile?, do: 0.0, else: 1.0), gap: 12.0],
      [
        Widgets.card(
          [key: :canvas_card, padding: 14.0, gap: 10.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :canvas_card_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                column([key: :canvas_titles, gap: 2.0, flex_grow: 1.0], [
                  text("BEAM RAM History (30s Rolling)",
                    key: :canvas_title,
                    font_size: 14.0,
                    font_weight: :semibold,
                    flex_shrink: 0.0,
                    color: Theme.color(theme, :text)
                  ),
                  text(
                    if(mobile?,
                      do: "Hardware-accelerated 2D Canvas",
                      else: "Hardware-accelerated Vitro.Canvas 2D binary opcodes"
                    ),
                    key: :canvas_sub,
                    font_size: 11.0,
                    color: Theme.color(theme, :text_muted),
                    max_lines: 1,
                    text_overflow: :ellipsis
                  )
                ]),
                box(
                  [
                    key: :canvas_ram_badge,
                    padding: {3.0, 9.0},
                    border_radius: 8.0,
                    background_color: Theme.color(theme, :surface_alt),
                    border_width: 1.0,
                    border_color: Theme.color(theme, :border),
                    align: :center,
                    justify: :center,
                    flex_shrink: 0.0
                  ],
                  [
                    text("#{snap.ram_mb} MB",
                      key: :canvas_ram_badge_text,
                      font_size: 11.0,
                      font_weight: :semibold,
                      tabular_nums: true,
                      flex_shrink: 0.0,
                      color: Theme.color(theme, :text)
                    )
                  ]
                )
              ]
            ),
            canvas(
              key: :beam_sparkline_canvas,
              width: canvas_w,
              height: canvas_h,
              commands: canvas_bin,
              antialias: true,
              border_radius: 10.0,
              border_width: 1.0,
              border_color: Theme.color(theme, :border)
            )
          ]
        ),
        render_metric_grid(snap, theme, accent_soft, mobile?),
        Widgets.card(
          [key: :memory_pools_card, padding: 14.0, gap: 10.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :pools_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                text("BEAM Memory Breakdown",
                  key: :pools_title,
                  font_size: 14.0,
                  font_weight: :semibold,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text)
                ),
                text("GC runs: #{state.gc_count} (#{format_gc_delta(state.last_gc_kb)})",
                  key: :gc_stats_text,
                  font_size: 11.0,
                  tabular_nums: true,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text_muted)
                )
              ]
            ),
            pool_bar(
              :pool_procs,
              "Processes",
              snap.proc_bytes,
              snap.total_bytes,
              :primary,
              bar_w,
              theme
            ),
            pool_bar(
              :pool_ets,
              "ETS Tables",
              snap.ets_bytes,
              snap.total_bytes,
              :success,
              bar_w,
              theme
            ),
            pool_bar(
              :pool_bin,
              "Refc Binaries",
              snap.bin_bytes,
              snap.total_bytes,
              :warning,
              bar_w,
              theme
            ),
            pool_bar(
              :pool_code,
              "Loaded Code",
              snap.code_bytes,
              snap.total_bytes,
              :danger,
              bar_w,
              theme
            ),
            row([key: :gc_actions, gap: 10.0, align: :center, flex_shrink: 0.0], [
              Widgets.button("Run Garbage Collect",
                key: :run_gc_btn,
                variant: :primary,
                flex_shrink: 0.0,
                animate_ms: 120,
                on_click: :run_gc,
                theme: theme
              ),
              Widgets.button("Sample Now",
                key: :sample_now_btn,
                variant: :secondary,
                flex_shrink: 0.0,
                animate_ms: 120,
                on_click: :sample_now,
                theme: theme
              )
            ])
          ]
        )
      ]
    )
  end

  ## Tab 2: 100,000-Row Virtualized Sortable DataTable

  defp render_tab_body(%{active_tab: :data} = state, theme, _accent_soft, mobile?) do
    {vw, vh} = state.viewport
    row_count = dataset_count(state.filtered_indices)
    fetch_fn = build_dataset_fetch_fn(state)

    columns =
      if mobile? do
        [
          %{key: :id, label: "ID", width: 58.0},
          %{key: :service, label: "Service", width: 120.0},
          %{key: :latency, label: "Latency", width: 72.0},
          %{key: :status, label: "Status", width: 74.0}
        ]
      else
        [
          %{key: :id, label: "ID", width: 92.0},
          %{key: :service, label: "Service", width: 220.0},
          %{key: :latency, label: "Latency (ms)", width: 130.0},
          %{key: :status, label: "Status", width: 140.0}
        ]
      end

    table_w =
      if mobile? do
        max(300.0, vw - 28.0)
      else
        max(560.0, min(840.0, vw - 262.0))
      end

    table_h =
      if mobile? do
        max(200.0, vh - 436.0)
      else
        max(260.0, vh - 330.0)
      end

    selected_row =
      if is_integer(state.data_selected_idx) and state.data_selected_idx >= 0 and
           state.data_selected_idx < row_count do
        fetch_fn.(state.data_selected_idx)
      else
        nil
      end

    search_input =
      text_input(
        key: :data_search_input,
        value: state.data_search,
        placeholder: "Filter 100k rows (service, status, ID)...",
        width: if(mobile?, do: {:percent, 100.0}, else: :auto),
        flex_grow: if(mobile?, do: 0.0, else: 1.0),
        height: 38.0,
        padding: {0.0, 12.0},
        font_size: 13.0,
        color: Theme.color(theme, :text),
        placeholder_color: Theme.color(theme, :text_muted),
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: 10.0,
        focus_ring_color: Theme.color(theme, :focus_ring),
        on_change: :data_search_changed
      )

    rows_badge =
      Widgets.badge("#{format_count(row_count)} rows • < 40 mounted nodes",
        key: :data_rows_badge,
        variant: :success,
        flex_shrink: 0.0,
        theme: theme
      )

    toolbar =
      if mobile? do
        column([key: :data_toolbar, gap: 6.0, flex_shrink: 0.0], [
          search_input,
          row([key: :data_badge_row, justify: :start, align: :center], [rows_badge])
        ])
      else
        row(
          [
            key: :data_toolbar,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            search_input,
            rows_badge
          ]
        )
      end

    column([key: :data_tab, flex_grow: 1.0, gap: 10.0], [
      toolbar,
      Advanced.data_table(
        columns,
        {row_count, fetch_fn},
        key: :showcase_data_table,
        width: table_w,
        viewport_height: table_h,
        row_height: 34.0,
        overscan: 3,
        sort_by: state.data_sort_by,
        sort_dir: state.data_sort_dir,
        on_sort: :data_sort,
        selected_row: state.data_selected_idx,
        on_select: :data_select_row,
        scroll_y: state.data_scroll_y,
        on_scroll: :data_scrolled,
        theme: theme
      ),
      Widgets.card([key: :data_detail_card, padding: 12.0, gap: 6.0, theme: theme], [
        row([key: :data_detail_row, align: :center, justify: :space_between, gap: 8.0], [
          text("Selected Row Inspector",
            key: :data_detail_title,
            font_size: 12.0,
            font_weight: :semibold,
            color: Theme.color(theme, :text_muted)
          ),
          text("Sort: #{state.data_sort_by} (#{state.data_sort_dir})",
            key: :data_sort_label,
            font_size: 11.0,
            color: Theme.color(theme, :primary)
          )
        ]),
        if selected_row do
          row([key: :data_selected_values, align: :center, gap: 14.0], [
            text("##{selected_row.id}",
              key: :sel_id,
              font_size: 14.0,
              font_weight: :bold,
              tabular_nums: true,
              color: Theme.color(theme, :text)
            ),
            text(selected_row.service,
              key: :sel_service,
              font_size: 13.0,
              color: Theme.color(theme, :primary)
            ),
            text("#{selected_row.latency} ms",
              key: :sel_latency,
              font_size: 13.0,
              tabular_nums: true,
              color: Theme.color(theme, :text)
            ),
            Widgets.badge(selected_row.status,
              key: :sel_status_badge,
              variant: status_variant(selected_row.status),
              theme: theme
            )
          ])
        else
          text("No matching rows for current filter.",
            key: :sel_empty,
            font_size: 13.0,
            color: Theme.color(theme, :text_muted)
          )
        end
      ])
    ])
  end

  ## Tab 3: Validated Form + DatePicker + ColorPicker + RichText

  defp render_tab_body(%{active_tab: :form} = state, theme, _accent_soft, mobile?) do
    form_card = render_form_card(state, theme, mobile?)
    identity_card = render_identity_card(state, theme, mobile?)
    pickers_row = render_pickers_section(state, theme, mobile?)
    rich_card = render_rich_text_card(state, theme, mobile?)

    children =
      if mobile? do
        [form_card, identity_card, pickers_row, rich_card]
      else
        bottom_row =
          row(
            [key: :form_bottom_row, gap: 12.0, align: :stretch, flex_shrink: 0.0],
            [
              box(
                [
                  key: :form_identity_slot,
                  flex_grow: 1.0,
                  flex_shrink: 1.0,
                  direction: :column
                ],
                [identity_card]
              ),
              box(
                [
                  key: :form_rich_slot,
                  width: 300.0,
                  flex_shrink: 0.0,
                  direction: :column
                ],
                [rich_card]
              )
            ]
          )

        [form_card, pickers_row, bottom_row]
      end

    column(
      [
        key: :form_tab,
        flex_grow: if(mobile?, do: 0.0, else: 1.0),
        flex_shrink: if(mobile?, do: 0.0, else: 1.0),
        gap: if(mobile?, do: 12.0, else: 8.0)
      ],
      children
    )
  end

  ## Tab 4: Live OTP Fault-Tolerance & Persistence Lab

  defp render_tab_body(%{active_tab: :otp} = state, theme, accent_soft, mobile?) do
    column(
      [
        key: :otp_tab,
        flex_grow: if(mobile?, do: 0.0, else: 1.0),
        flex_shrink: if(mobile?, do: 0.0, else: 1.0),
        gap: 12.0
      ],
      [
        component(VitroShowcaseApp.ResilientWorker, :resilient_worker, %{
          theme: theme,
          recoveries: state.crash_recoveries,
          accent_soft: accent_soft,
          mobile?: mobile?
        }),
        Widgets.card(
          [key: :otp_telemetry_card, padding: 14.0, gap: 8.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :otp_telemetry_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                text("OTP Supervision Tree",
                  key: :otp_telemetry_title,
                  font_size: 14.0,
                  font_weight: :semibold,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text)
                ),
                Widgets.badge("#{state.crash_recoveries} recoveries",
                  key: :otp_recoveries_badge,
                  variant: if(state.crash_recoveries > 0, do: :warning, else: :primary),
                  flex_shrink: 0.0,
                  theme: theme
                )
              ]
            ),
            text(state.last_recovery_msg,
              key: :otp_recovery_msg,
              font_size: 12.0,
              color: Theme.color(theme, :text_muted)
            )
          ]
        ),
        Widgets.card(
          [key: :store_lab_card, padding: 14.0, gap: 10.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :store_lab_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                text(
                  if(mobile?,
                    do: "Vitro.Store Scratchpad",
                    else: "Vitro.Store Persistent Scratchpad"
                  ),
                  key: :store_lab_title,
                  font_size: 14.0,
                  font_weight: :semibold,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text)
                ),
                Widgets.badge(state.scratchpad_status,
                  key: :store_status_badge,
                  variant: :success,
                  flex_shrink: 0.0,
                  theme: theme
                )
              ]
            ),
            text_input(
              key: :scratchpad_input,
              value: state.scratchpad,
              placeholder: "Write persistent notes backed by ETS + DETS...",
              width: {:percent, 100.0},
              height: 40.0,
              padding: {0.0, 12.0},
              font_size: 13.0,
              color: Theme.color(theme, :text),
              placeholder_color: Theme.color(theme, :text_muted),
              background_color: Theme.color(theme, :background),
              border_color: Theme.color(theme, :border),
              border_width: 1.0,
              border_radius: 10.0,
              focus_ring_color: Theme.color(theme, :focus_ring),
              on_change: :scratchpad_changed
            ),
            row(
              [
                key: :store_actions,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                row([key: :store_btns, gap: 8.0, align: :center, flex_shrink: 0.0], [
                  Widgets.button("Save to DETS",
                    key: :save_scratchpad_btn,
                    variant: :primary,
                    flex_shrink: 0.0,
                    animate_ms: 120,
                    on_click: :save_scratchpad,
                    theme: theme
                  ),
                  Widgets.button("Clear",
                    key: :clear_scratchpad_btn,
                    variant: :secondary,
                    flex_shrink: 0.0,
                    animate_ms: 120,
                    on_click: :clear_scratchpad,
                    theme: theme
                  )
                ]),
                text(format_store_label(state.store_path),
                  key: :store_path_label,
                  font_family: "monospace",
                  font_size: 11.0,
                  color: Theme.color(theme, :text_muted),
                  max_lines: 1,
                  text_overflow: :ellipsis
                )
              ]
            )
          ]
        ),
        render_native_plugins_card(state, theme, mobile?)
      ]
    )
  end

  ## Tab 5: 60 FPS GPU Canvas Stress Lab + Vitro.Async + Telemetry

  defp render_tab_body(%{active_tab: :stress} = state, theme, accent_soft, mobile?) do
    {vw, _vh} = state.viewport

    canvas_w =
      if mobile? do
        max(260.0, vw - 60.0)
      else
        max(420.0, min(820.0, vw - 296.0))
      end

    canvas_h = if(mobile?, do: 200.0, else: 256.0)

    canvas_bin =
      build_stress_canvas(
        state.stress_particles,
        state.stress_phase,
        canvas_w,
        canvas_h,
        theme
      )

    payload_kb = format_kb(byte_size(canvas_bin))
    latest = read_latest_frame(state.profiler_ets)

    status_badge =
      if state.stress_running do
        Widgets.badge("60 FPS LIVE",
          key: :stress_status_badge,
          variant: :success,
          flex_shrink: 0.0,
          theme: theme
        )
      else
        Widgets.badge("PAUSED",
          key: :stress_status_badge,
          variant: :secondary,
          flex_shrink: 0.0,
          theme: theme
        )
      end

    toggle_btn =
      Widgets.button(
        if(state.stress_running, do: "Pause", else: "Start 60 FPS"),
        key: :stress_toggle_btn,
        variant: :primary,
        min_width: if(mobile?, do: 116.0, else: 132.0),
        min_height: 30.0,
        padding: if(mobile?, do: {7.0, 12.0}, else: {8.0, 16.0}),
        flex_shrink: 0.0,
        animate_ms: 120,
        on_click: :toggle_stress,
        theme: theme
      )

    density_pills =
      row(
        [key: :stress_density_pills, align: :center, gap: 6.0, flex_shrink: 0.0],
        Enum.map(@stress_counts, fn count ->
          selected? = state.stress_particle_count == count

          box(
            [
              key: {:stress_count_pill, count},
              min_width: 44.0,
              height: 32.0,
              padding: {0.0, 10.0},
              border_radius: 8.0,
              align: :center,
              justify: :center,
              flex_shrink: 0.0,
              border_width: 1.0,
              border_color:
                if(selected?, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)),
              background_color:
                if(selected?,
                  do: Theme.color(theme, :primary),
                  else: Theme.color(theme, :background)
                ),
              a11y_role: :button,
              a11y_label: "#{count} particles",
              on_click: {:set_stress_count, count}
            ],
            [
              text("#{count}",
                key: {:stress_count_text, count},
                font_size: 12.0,
                font_weight: if(selected?, do: :bold, else: :medium),
                tabular_nums: true,
                align: :center,
                flex_shrink: 0.0,
                color:
                  if(selected?,
                    do: Theme.color(theme, :primary_text),
                    else: Theme.color(theme, :text)
                  )
              )
            ]
          )
        end)
      )

    burst_btn =
      Widgets.button("Burst 500 Async Tasks",
        key: :stress_burst_btn,
        variant: :secondary,
        min_width: 196.0,
        min_height: 30.0,
        padding: if(mobile?, do: {7.0, 14.0}, else: {8.0, 16.0}),
        flex_shrink: 0.0,
        animate_ms: 120,
        on_click: :burst_async_tasks,
        theme: theme
      )

    controls_section =
      if mobile? do
        column([key: :stress_controls_mobile, gap: 8.0, flex_shrink: 0.0], [
          row(
            [
              key: :stress_controls_top,
              align: :center,
              justify: :space_between,
              gap: 8.0,
              flex_shrink: 0.0
            ],
            [toggle_btn, density_pills]
          ),
          row([key: :stress_controls_bottom, align: :center, gap: 8.0, flex_shrink: 0.0], [
            burst_btn
          ])
        ])
      else
        row(
          [
            key: :stress_controls_row,
            align: :center,
            justify: :space_between,
            gap: 10.0,
            flex_shrink: 0.0
          ],
          [
            row([key: :stress_controls_left, align: :center, gap: 10.0, flex_shrink: 0.0], [
              toggle_btn,
              text("Particles",
                key: :stress_density_lbl,
                font_size: 12.0,
                font_weight: :semibold,
                flex_shrink: 0.0,
                color: Theme.color(theme, :text_muted)
              ),
              density_pills
            ]),
            burst_btn
          ]
        )
      end

    async_status_label =
      cond do
        state.async_running? ->
          "#{state.async_completed}/#{state.async_total} running"

        state.async_total > 0 ->
          "#{state.async_completed}/#{state.async_total} (#{fmt_ms_value(state.async_elapsed_ms)})"

        true ->
          "Ready"
      end

    async_badge =
      Widgets.badge(
        cond do
          state.async_running? -> "Async #{state.async_completed}/#{state.async_total}"
          state.async_total > 0 -> "500 Done • #{fmt_ms_value(state.async_elapsed_ms)}"
          true -> "Vitro.Async Idle"
        end,
        key: :stress_async_badge,
        variant:
          cond do
            state.async_running? -> :warning
            state.async_total > 0 -> :success
            true -> :primary
          end,
        flex_shrink: 0.0,
        theme: theme
      )

    telemetry_grid =
      if mobile? do
        column([key: :stress_telemetry_mobile, gap: 8.0, flex_shrink: 0.0], [
          row([key: :stress_tm_r1, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(
              :total,
              "Total Frame",
              fmt_us_ms(latest.total_us),
              theme,
              accent_soft
            ),
            stress_stat_tile(
              :reconcile,
              "Reconcile",
              fmt_us_ms(latest.reconcile_us),
              theme,
              accent_soft
            )
          ]),
          row([key: :stress_tm_r2, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(:layout, "Layout", fmt_us_ms(latest.layout_us), theme, accent_soft),
            stress_stat_tile(:encode, "Encode", fmt_us_ms(latest.encode_us), theme, accent_soft)
          ]),
          row([key: :stress_tm_r3, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(:driver, "Driver", fmt_us_ms(latest.driver_us), theme, accent_soft),
            stress_stat_tile(
              :particles,
              "Particles",
              "#{state.stress_particle_count}",
              theme,
              accent_soft
            )
          ]),
          row([key: :stress_tm_r4, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(:payload, "Payload", "#{payload_kb} KB", theme, accent_soft),
            stress_stat_tile(:async, "Async Tasks", async_status_label, theme, accent_soft)
          ])
        ])
      else
        column([key: :stress_telemetry_desktop, gap: 8.0, flex_shrink: 0.0], [
          row([key: :stress_td_r1, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(
              :total,
              "Total Frame",
              fmt_us_ms(latest.total_us),
              theme,
              accent_soft
            ),
            stress_stat_tile(
              :reconcile,
              "Reconcile",
              fmt_us_ms(latest.reconcile_us),
              theme,
              accent_soft
            ),
            stress_stat_tile(:layout, "Layout", fmt_us_ms(latest.layout_us), theme, accent_soft),
            stress_stat_tile(:encode, "Encode", fmt_us_ms(latest.encode_us), theme, accent_soft),
            stress_stat_tile(:driver, "Driver", fmt_us_ms(latest.driver_us), theme, accent_soft)
          ]),
          row([key: :stress_td_r2, gap: 8.0, flex_shrink: 0.0], [
            stress_stat_tile(
              :particles,
              "Active Particles",
              "#{state.stress_particle_count}",
              theme,
              accent_soft
            ),
            stress_stat_tile(
              :payload,
              "Canvas Payload",
              "#{payload_kb} KB",
              theme,
              accent_soft
            ),
            stress_stat_tile(
              :async,
              "Vitro.Async Burst",
              async_status_label,
              theme,
              accent_soft
            )
          ])
        ])
      end

    column(
      [
        key: :stress_tab,
        flex_grow: if(mobile?, do: 0.0, else: 1.0),
        flex_shrink: if(mobile?, do: 0.0, else: 1.0),
        gap: 12.0
      ],
      [
        Widgets.card(
          [key: :stress_canvas_card, padding: 12.0, gap: 8.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :stress_canvas_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                row([key: :stress_hdr_left, align: :center, gap: 8.0, flex_shrink: 0.0], [
                  text(
                    if(mobile?,
                      do: "60 FPS Canvas Lab",
                      else: "Particle & Sine-Wave GPU Canvas"
                    ),
                    key: :stress_canvas_title,
                    font_size: 14.0,
                    font_weight: :semibold,
                    flex_shrink: 0.0,
                    color: Theme.color(theme, :text)
                  ),
                  text("Frame ##{state.stress_frame}",
                    key: :stress_frame_count,
                    font_size: 11.0,
                    tabular_nums: true,
                    flex_shrink: 0.0,
                    color: Theme.color(theme, :text_muted)
                  )
                ]),
                status_badge
              ]
            ),
            canvas(
              key: :stress_canvas,
              width: canvas_w,
              height: canvas_h,
              commands: canvas_bin,
              antialias: true,
              border_radius: 10.0,
              border_width: 1.0,
              border_color: Theme.color(theme, :border)
            ),
            controls_section
          ]
        ),
        Widgets.card(
          [key: :stress_telemetry_card, padding: 12.0, gap: 8.0, flex_shrink: 0.0, theme: theme],
          [
            row(
              [
                key: :stress_telemetry_hdr,
                align: :center,
                justify: :space_between,
                gap: 8.0,
                flex_shrink: 0.0
              ],
              [
                text(
                  if(mobile?,
                    do: "Vitro.Telemetry Pipeline",
                    else: "Vitro.Telemetry Frame Pipeline"
                  ),
                  key: :stress_telemetry_title,
                  font_size: 14.0,
                  font_weight: :semibold,
                  flex_shrink: 0.0,
                  color: Theme.color(theme, :text)
                ),
                async_badge
              ]
            ),
            telemetry_grid
          ]
        )
      ]
    )
  end

  ## Sub-Renderers

  defp stress_stat_tile(id, label, value, theme, accent_soft) do
    box(
      [
        key: {:stress_stat, id},
        flex_grow: 1.0,
        padding: {8.0, 10.0},
        gap: 3.0,
        direction: :column,
        border_radius: 8.0,
        border_width: 1.0,
        border_color: Theme.color(theme, :border),
        background_color: Theme.color(theme, :background)
      ],
      [
        text(label,
          key: {:stress_stat_lbl, id},
          font_size: 10.0,
          font_weight: :semibold,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text_muted),
          max_lines: 1
        ),
        text(value,
          key: {:stress_stat_val, id},
          font_size: 14.0,
          font_weight: :bold,
          tabular_nums: true,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text),
          max_lines: 1
        ),
        box(
          [
            key: {:stress_stat_bar, id},
            height: 2.0,
            width: {:percent, 100.0},
            border_radius: 1.0,
            background_color: accent_soft
          ],
          []
        )
      ]
    )
  end

  defp render_metric_grid(snap, theme, accent_soft, true) do
    column([key: :metrics_mobile_grid, gap: 8.0], [
      row([key: :metrics_m_row1, gap: 8.0], [
        metric_card(:ram, "Total RAM", "#{snap.ram_mb} MB", "BEAM Alloc", theme, accent_soft),
        metric_card(:procs, "Processes", "#{snap.processes}", "Actors", theme, accent_soft)
      ]),
      row([key: :metrics_m_row2, gap: 8.0], [
        metric_card(:sched, "Schedulers", "#{snap.schedulers}", "Online", theme, accent_soft),
        metric_card(:uptime, "Uptime", snap.uptime_str, "Wall Clock", theme, accent_soft)
      ])
    ])
  end

  defp render_metric_grid(snap, theme, accent_soft, false) do
    row([key: :metrics_desktop_grid, gap: 10.0], [
      metric_card(:ram, "Total RAM", "#{snap.ram_mb} MB", "BEAM Allocated", theme, accent_soft),
      metric_card(:procs, "Processes", "#{snap.processes}", "Live Actors", theme, accent_soft),
      metric_card(:sched, "Schedulers", "#{snap.schedulers}", "Online Cores", theme, accent_soft),
      metric_card(:uptime, "Uptime", snap.uptime_str, "Wall Clock", theme, accent_soft)
    ])
  end

  defp metric_card(id, label, value, subtitle, theme, accent_soft) do
    Widgets.card(
      [
        key: {:metric_card, id},
        flex_grow: 1.0,
        padding: 12.0,
        gap: 4.0,
        theme: theme
      ],
      [
        text(label,
          key: {:metric_label, id},
          font_size: 11.0,
          color: Theme.color(theme, :text_muted)
        ),
        text(value,
          key: {:metric_val, id},
          font_size: 20.0,
          font_weight: :bold,
          tabular_nums: true,
          color: Theme.color(theme, :text)
        ),
        box(
          [
            key: {:metric_sub_pill, id},
            padding: {2.0, 7.0},
            border_radius: 6.0,
            background_color: accent_soft
          ],
          [
            text(subtitle,
              key: {:metric_sub, id},
              font_size: 10.0,
              font_weight: :medium,
              color: Theme.color(theme, :text)
            )
          ]
        )
      ]
    )
  end

  defp pool_bar(id, label, bytes, total_bytes, variant, bar_w, theme) do
    total = max(1, total_bytes)
    ratio = bytes / total
    mb = Float.round(bytes / 1_048_576, 1)

    column([key: id, gap: 4.0], [
      row([key: {id, :hdr}, align: :center, justify: :space_between], [
        text(label,
          key: {id, :lbl},
          font_size: 12.0,
          color: Theme.color(theme, :text)
        ),
        text("#{mb} MB (#{Float.round(ratio * 100.0, 1)}%)",
          key: {id, :val},
          font_size: 12.0,
          tabular_nums: true,
          min_width: 145.0,
          align: :right,
          max_lines: 1,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text_muted)
        )
      ]),
      Widgets.progress(ratio,
        key: {id, :bar},
        width: bar_w,
        height: 7.0,
        variant: variant,
        theme: theme
      )
    ])
  end

  defp render_form_card(state, theme, mobile?) do
    valid? = Form.valid?(state.form)
    input_h = if(mobile?, do: 36.0, else: 30.0)

    fields_nodes =
      if mobile? do
        [
          form_field(:name, "Full Name", "Required (min 3 chars)", state.form, theme, input_h),
          form_field(:email, "Email Address", "name@domain.com", state.form, theme, input_h),
          form_field(
            :notes,
            "Release Notes",
            "Optional (min 5 chars)",
            state.form,
            theme,
            input_h
          )
        ]
      else
        [
          row([key: :form_top_row, gap: 12.0, align: :start, flex_shrink: 0.0], [
            form_field(:name, "Full Name", "Required (min 3 chars)", state.form, theme, input_h,
              width: {:percent, 49.0},
              flex_grow: 1.0,
              flex_shrink: 1.0
            ),
            form_field(:email, "Email Address", "name@domain.com", state.form, theme, input_h,
              width: {:percent, 49.0},
              flex_grow: 1.0,
              flex_shrink: 1.0
            )
          ]),
          form_field(
            :notes,
            "Release Notes",
            "Optional (min 5 chars)",
            state.form,
            theme,
            input_h
          )
        ]
      end

    submitted_node =
      if state.form_submitted do
        text("Submitted: #{state.form_submitted[:name]} <#{state.form_submitted[:email]}>",
          key: :form_submitted_text,
          font_size: 12.0,
          color: Theme.color(theme, :success),
          max_lines: 1,
          text_overflow: :ellipsis
        )
      else
        nil
      end

    actions_row =
      row([key: :form_actions, align: :center, gap: 10.0, flex_shrink: 0.0], [
        Widgets.button("Validate & Submit",
          key: :form_submit_btn,
          variant: :primary,
          min_width: 176.0,
          padding: if(mobile?, do: {8.0, 18.0}, else: {6.0, 16.0}),
          flex_shrink: 0.0,
          animate_ms: 120,
          on_click: :submit_form,
          theme: theme
        ),
        Widgets.button("Reset Form",
          key: :form_reset_btn,
          variant: :secondary,
          min_width: 124.0,
          padding: if(mobile?, do: {8.0, 16.0}, else: {6.0, 14.0}),
          flex_shrink: 0.0,
          animate_ms: 120,
          on_click: :reset_form,
          theme: theme
        ),
        if(not mobile?, do: submitted_node, else: nil)
      ])

    Widgets.card(
      [
        key: :validated_form_card,
        padding: if(mobile?, do: 14.0, else: {10.0, 14.0}),
        gap: if(mobile?, do: 10.0, else: 6.0),
        flex_shrink: 0.0,
        theme: theme
      ],
      [
        row(
          [key: :form_hdr, align: :center, justify: :space_between, gap: 8.0, flex_shrink: 0.0],
          [
            text("Vitro.Form Validation (Tab / Shift+Tab)",
              key: :form_title,
              font_size: if(mobile?, do: 13.0, else: 14.0),
              font_weight: :semibold,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text),
              max_lines: 1
            ),
            Widgets.badge(if(valid?, do: "Valid", else: "Check Errors"),
              key: :form_status_badge,
              variant: if(valid?, do: :success, else: :danger),
              flex_shrink: 0.0,
              theme: theme
            )
          ]
        )
      ] ++
        fields_nodes ++
        [actions_row | if(mobile? and submitted_node != nil, do: [submitted_node], else: [])]
    )
  end

  defp form_field(field, label, placeholder, form, theme, input_h, extra_opts \\ []) do
    val = Map.get(form.values, field, "")
    err = Form.field_error(form, field)

    column(
      Keyword.merge([key: {:field_group, field}, gap: 4.0, flex_shrink: 0.0], extra_opts),
      [
        text(label,
          key: {:field_label, field},
          font_size: 12.0,
          font_weight: :semibold,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text)
        ),
        text_input(
          key: {:field_input, field},
          value: val,
          placeholder: placeholder,
          width: {:percent, 100.0},
          height: input_h,
          padding: {0.0, 10.0},
          font_size: 13.0,
          color: Theme.color(theme, :text),
          placeholder_color: Theme.color(theme, :text_muted),
          background_color: Theme.color(theme, :background),
          border_color:
            if(err, do: Theme.color(theme, :danger), else: Theme.color(theme, :border)),
          border_width: 1.0,
          border_radius: 8.0,
          focus_ring_color: Theme.color(theme, :focus_ring),
          on_change: {:form_changed, field}
        ),
        if err do
          text(err,
            key: {:field_err, field},
            font_size: 11.0,
            flex_shrink: 0.0,
            color: Theme.color(theme, :danger)
          )
        else
          nil
        end
      ]
    )
  end

  defp render_pickers_section(state, theme, mobile?) do
    date_card =
      column([key: :date_picker_col, gap: 6.0, flex_shrink: 0.0], [
        row(
          [
            key: :date_hdr,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            text("DatePicker (%Date{})",
              key: :date_title,
              font_size: 13.0,
              font_weight: :semibold,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text)
            ),
            text(Date.to_iso8601(state.selected_date),
              key: :selected_date_label,
              font_family: "monospace",
              font_size: 12.0,
              tabular_nums: true,
              min_width: 88.0,
              align: :end,
              flex_shrink: 0.0,
              color: Theme.color(theme, :primary)
            )
          ]
        ),
        Advanced.date_picker(
          state.selected_date,
          key: :showcase_date_picker,
          year: state.calendar_year,
          month: state.calendar_month,
          cell_height: if(mobile?, do: 28.0, else: 26.0),
          padding: if(mobile?, do: 12.0, else: {10.0, 14.0}),
          on_prev_month: :prev_month,
          on_next_month: :next_month,
          on_select: :select_date,
          theme: theme
        )
      ])

    color_card =
      column([key: :color_picker_col, gap: 6.0, flex_grow: 1.0, flex_shrink: 0.0], [
        text("Live Accent ColorPicker",
          key: :color_title,
          font_size: 13.0,
          font_weight: :semibold,
          flex_shrink: 0.0,
          color: Theme.color(theme, :text)
        ),
        Advanced.color_picker(
          state.accent_color,
          key: :showcase_color_picker,
          presets: @accent_presets,
          bar_width: if(mobile?, do: 150.0, else: 220.0),
          padding: if(mobile?, do: 12.0, else: {10.0, 14.0}),
          on_select: :select_accent,
          theme: theme
        )
      ])

    if mobile? do
      column([key: :pickers_mobile_col, gap: 12.0, flex_shrink: 0.0], [date_card, color_card])
    else
      row(
        [key: :pickers_desktop_row, gap: 16.0, align: :start, flex_shrink: 0.0],
        [date_card, color_card]
      )
    end
  end

  defp render_identity_card(state, theme, mobile?) do
    input_h = if(mobile?, do: 34.0, else: 30.0)

    icon_presets = [
      {"Crystal V", "default"},
      {"Bolt", "sf:bolt.fill:#38BDF8"},
      {"Flame", "sf:flame.fill:#F97316"},
      {"CPU", "sf:cpu:#A855F7"}
    ]

    icon_badge_label =
      cond do
        effective_app_icon(state.app_icon) == "default" -> "Crystal V"
        String.starts_with?(state.app_icon, "sf:") -> "SF Symbol"
        true -> "Custom File"
      end

    name_field =
      column(
        [
          key: :identity_name_field,
          gap: 3.0,
          flex_grow: if(mobile?, do: 0.0, else: 1.0),
          flex_shrink: 1.0
        ],
        [
          text("App & Menu Name",
            key: :identity_name_lbl,
            font_size: 11.0,
            font_weight: :semibold,
            flex_shrink: 0.0,
            color: Theme.color(theme, :text_muted)
          ),
          text_input(
            key: :app_name_input,
            value: state.app_name,
            placeholder: "Vitro Showcase",
            width: {:percent, 100.0},
            height: input_h,
            padding: {0.0, 10.0},
            font_size: 12.0,
            color: Theme.color(theme, :text),
            placeholder_color: Theme.color(theme, :text_muted),
            background_color: Theme.color(theme, :background),
            border_color: Theme.color(theme, :border),
            border_width: 1.0,
            border_radius: 8.0,
            focus_ring_color: Theme.color(theme, :focus_ring),
            on_change: :app_name_changed
          )
        ]
      )

    icon_field =
      column(
        [
          key: :identity_icon_field,
          gap: 3.0,
          flex_grow: if(mobile?, do: 0.0, else: 1.0),
          flex_shrink: 1.0
        ],
        [
          text("Dock Icon (.png/.icns or sf:)",
            key: :identity_icon_lbl,
            font_size: 11.0,
            font_weight: :semibold,
            flex_shrink: 0.0,
            color: Theme.color(theme, :text_muted)
          ),
          text_input(
            key: :app_icon_input,
            value: state.app_icon,
            placeholder: "/path/to/icon.png or sf:bolt.fill:#38BDF8",
            width: {:percent, 100.0},
            height: input_h,
            padding: {0.0, 10.0},
            font_size: 12.0,
            color: Theme.color(theme, :text),
            placeholder_color: Theme.color(theme, :text_muted),
            background_color: Theme.color(theme, :background),
            border_color: Theme.color(theme, :border),
            border_width: 1.0,
            border_radius: 8.0,
            focus_ring_color: Theme.color(theme, :focus_ring),
            on_change: :app_icon_changed
          )
        ]
      )

    inputs_section =
      if mobile? do
        column([key: :identity_inputs_mobile, gap: 8.0, flex_shrink: 0.0], [
          name_field,
          icon_field
        ])
      else
        row([key: :identity_inputs_desktop, gap: 10.0, align: :start, flex_shrink: 0.0], [
          name_field,
          icon_field
        ])
      end

    preset_buttons =
      icon_presets
      |> Enum.with_index()
      |> Enum.map(fn {{label, spec}, idx} ->
        selected? = effective_app_icon(state.app_icon) == spec

        Widgets.button(label,
          key: {:app_icon_preset, idx},
          variant: if(selected?, do: :primary, else: :secondary),
          padding: if(mobile?, do: {6.0, 10.0}, else: {5.0, 10.0}),
          flex_grow: if(mobile?, do: 1.0, else: 0.0),
          flex_shrink: 0.0,
          animate_ms: 120,
          on_click: {:set_app_icon, spec},
          theme: theme
        )
      end)

    presets_section =
      if mobile? do
        [row_a, row_b] = Enum.chunk_every(preset_buttons, 2)

        column([key: :identity_presets_mobile, gap: 6.0, flex_shrink: 0.0], [
          row([key: :identity_presets_r1, gap: 6.0, flex_shrink: 0.0], row_a),
          row([key: :identity_presets_r2, gap: 6.0, flex_shrink: 0.0], row_b)
        ])
      else
        row(
          [key: :identity_presets_desktop, gap: 6.0, align: :center, flex_shrink: 0.0],
          preset_buttons
        )
      end

    Widgets.card(
      [
        key: :app_identity_card,
        padding: if(mobile?, do: 12.0, else: {10.0, 14.0}),
        gap: if(mobile?, do: 8.0, else: 6.0),
        flex_grow: if(mobile?, do: 0.0, else: 1.0),
        flex_shrink: 0.0,
        theme: theme
      ],
      [
        row(
          [
            key: :identity_hdr,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            text("App Identity & Dock Icon",
              key: :identity_title,
              font_size: 13.0,
              font_weight: :semibold,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text)
            ),
            Widgets.badge(icon_badge_label,
              key: :identity_icon_badge,
              variant: :primary,
              flex_shrink: 0.0,
              theme: theme
            )
          ]
        ),
        inputs_section,
        presets_section
      ]
    )
  end

  defp render_rich_text_card(state, theme, mobile?) do
    Widgets.card(
      [
        key: :rich_text_card,
        padding: if(mobile?, do: 12.0, else: {10.0, 14.0}),
        gap: 6.0,
        flex_grow: 1.0,
        flex_shrink: 0.0,
        theme: theme
      ],
      [
        row(
          [key: :rich_hdr, align: :center, justify: :space_between, gap: 8.0, flex_shrink: 0.0],
          [
            text("RichText Inline Spans",
              key: :rich_title,
              font_size: 13.0,
              font_weight: :semibold,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text)
            ),
            text("Link clicks: #{state.rich_link_clicks}",
              key: :rich_clicks_label,
              font_size: 11.0,
              tabular_nums: true,
              min_width: 96.0,
              align: :end,
              flex_shrink: 0.0,
              color: Theme.color(theme, :text_muted)
            )
          ]
        ),
        Advanced.rich_text(
          [
            %{text: "Vitro ", bold: true, size: 12.5},
            %{text: "OTP 28", code: true, size: 12.0},
            %{text: " • ", color: Theme.color(theme, :text_muted), size: 12.5},
            %{text: "Inspect Live Link", size: 12.5, on_click: :rich_link_clicked}
          ],
          key: :showcase_rich_text,
          theme: theme
        )
      ]
    )
  end

  defp render_native_plugins_card(state, theme, mobile?) do
    button_specs = [
      {:plugin_device_info, "Device Info", :secondary},
      {:plugin_haptic, "Haptic Tap", :secondary},
      {:plugin_secret_put, "Save Secret", :primary},
      {:plugin_secret_get, "Read Secret", :secondary},
      {:plugin_biometrics, "Biometrics", :secondary},
      {:plugin_share, "Share", :secondary},
      {:plugin_emit_event, "Emit Event", :primary}
    ]

    buttons =
      Enum.map(button_specs, fn {tag, label, variant} ->
        Widgets.button(label,
          key: {:plugin_btn, tag},
          variant: variant,
          padding: if(mobile?, do: {6.0, 10.0}, else: {6.0, 12.0}),
          flex_grow: if(mobile?, do: 1.0, else: 0.0),
          flex_shrink: 0.0,
          animate_ms: 120,
          a11y_role: :button,
          a11y_label: label,
          on_click: tag,
          theme: theme
        )
      end)

    button_rows =
      if mobile? do
        buttons
        |> Enum.chunk_every(2)
        |> Enum.with_index()
        |> Enum.map(fn {chunk, idx} ->
          row(
            [key: {:plugins_btn_row_m, idx}, width: {:percent, 100.0}, gap: 6.0, flex_shrink: 0.0],
            chunk
          )
        end)
      else
        {top_row, bottom_row} = Enum.split(buttons, 4)

        [
          row([key: :plugins_btn_row_1, gap: 8.0, align: :center, flex_shrink: 0.0], top_row),
          row([key: :plugins_btn_row_2, gap: 8.0, align: :center, flex_shrink: 0.0], bottom_row)
        ]
      end

    Widgets.card(
      [
        key: :native_plugins_card,
        padding: if(mobile?, do: 12.0, else: 10.0),
        gap: if(mobile?, do: 8.0, else: 6.0),
        flex_shrink: 0.0,
        theme: theme
      ],
      [
        row(
          [
            key: :plugins_hdr,
            align: :center,
            justify: :space_between,
            gap: 8.0,
            flex_shrink: 0.0
          ],
          [
            text("Native Plugins (Vitro.Channel)",
              key: :plugins_lab_title,
              font_size: if(mobile?, do: 13.0, else: 14.0),
              font_weight: :semibold,
              flex_shrink: 1.0,
              color: Theme.color(theme, :text),
              max_lines: 1,
              text_overflow: :ellipsis
            ),
            Widgets.badge("Vault: #{state.vault_status}",
              key: :plugins_vault_badge,
              variant: if(state.vault_status == "Saved", do: :success, else: :secondary),
              flex_shrink: 0.0,
              theme: theme
            )
          ]
        )
      ] ++
        button_rows ++
        [
          box(
            [
              key: :plugins_log_box,
              width: {:percent, 100.0},
              padding: {6.0, 10.0},
              gap: 8.0,
              direction: :row,
              align: :center,
              justify: :space_between,
              flex_shrink: 0.0,
              border_radius: 8.0,
              border_width: 1.0,
              border_color: Theme.color(theme, :border),
              background_color: Theme.color(theme, :background)
            ],
            [
              text(state.plugin_log,
                key: :plugins_log_text,
                flex_grow: 1.0,
                flex_shrink: 1.0,
                font_family: "monospace",
                font_size: 11.0,
                max_lines: 2,
                text_overflow: :ellipsis,
                color: Theme.color(theme, :text)
              ),
              text("Calls: #{state.plugin_calls}",
                key: :plugins_calls_text,
                font_size: 11.0,
                font_weight: :semibold,
                tabular_nums: true,
                flex_shrink: 0.0,
                color: Theme.color(theme, :primary)
              )
            ]
          )
        ]
    )
  end

  ## Events & Lifecycle

  @impl true
  def handle_event(:window_resize, %{data: %{width: w, height: h}}, state)
      when is_number(w) and is_number(h) do
    %{state | viewport: {w * 1.0, h * 1.0}}
  end

  def handle_event({:select_tab, tab}, _event, state)
      when tab in [:live, :data, :form, :otp, :stress] do
    if tab == :stress do
      if state.auto_refresh do
        cancel_stress_timer(state.stress_timer_ref)
        ref = Process.send_after(self(), :stress_tick, 16)
        %{state | active_tab: :stress, stress_running: true, stress_timer_ref: ref}
      else
        %{state | active_tab: :stress}
      end
    else
      cancel_stress_timer(state.stress_timer_ref)
      %{state | active_tab: tab, stress_running: false, stress_timer_ref: nil}
    end
  end

  def handle_event(:toggle_theme_mode, _event, state) do
    next_mode = if state.theme_mode == :dark, do: :light, else: :dark
    %{state | theme_mode: next_mode}
  end

  def handle_event({:select_accent, {:rgba, _, _, _, _} = rgba}, _event, state) do
    %{state | accent_color: rgba}
  end

  def handle_event(:toggle_devtools, _event, state) do
    %{state | devtools_open: not state.devtools_open}
  end

  def handle_event(:run_gc, _event, state) do
    before_bytes = :erlang.memory(:total)

    Enum.each(Process.list(), fn pid ->
      if Process.alive?(pid), do: :erlang.garbage_collect(pid)
    end)

    after_bytes = :erlang.memory(:total)
    reclaimed_kb = Float.round(max(0, before_bytes - after_bytes) / 1024, 1)
    beam = sample_beam()

    %{
      state
      | gc_count: state.gc_count + 1,
        last_gc_kb: reclaimed_kb,
        beam: beam,
        ram_history: push_sample(state.ram_history, beam.ram_mb)
    }
  end

  def handle_event(:sample_now, _event, state) do
    beam = sample_beam()

    %{
      state
      | beam: beam,
        ram_history: push_sample(state.ram_history, beam.ram_mb)
    }
  end

  def handle_event(:data_search_changed, %{data: %{text: text}}, state) do
    filtered = compute_filtered_indices(text)

    %{
      state
      | data_search: text,
        filtered_indices: filtered,
        data_scroll_y: 0.0,
        data_selected_idx: 0
    }
  end

  def handle_event({:data_sort, col_key}, _event, state) do
    next_dir =
      if state.data_sort_by == col_key do
        if state.data_sort_dir == :asc, do: :desc, else: :asc
      else
        :asc
      end

    %{
      state
      | data_sort_by: col_key,
        data_sort_dir: next_dir,
        data_scroll_y: 0.0,
        data_selected_idx: 0
    }
  end

  def handle_event({:data_select_row, idx}, _event, state) when is_integer(idx) do
    %{state | data_selected_idx: idx}
  end

  def handle_event(:data_scrolled, %{data: %{scroll_y: y}}, state) when is_number(y) do
    %{state | data_scroll_y: max(0.0, y * 1.0)}
  end

  def handle_event({:form_changed, field}, %{data: %{text: text}}, state) do
    form =
      state.form
      |> Form.touch(field)
      |> Form.set_field(field, text)

    %{state | form: form}
  end

  def handle_event(:submit_form, _event, state) do
    form =
      state.form
      |> Form.touch(:name)
      |> Form.touch(:email)
      |> Form.touch(:notes)
      |> Form.validate()

    submitted = if Form.valid?(form), do: Form.values(form), else: nil
    %{state | form: form, form_submitted: submitted}
  end

  def handle_event(:reset_form, _event, state) do
    form =
      Form.new(
        %{
          name: "Jose Valim",
          email: "jose@vitro.dev",
          notes: "Pure Elixir Native UI"
        },
        state.form.rules
      )

    %{state | form: form, form_submitted: nil}
  end

  def handle_event(:prev_month, _event, state) do
    {y, m} = shift_month(state.calendar_year, state.calendar_month, -1)
    %{state | calendar_year: y, calendar_month: m}
  end

  def handle_event(:next_month, _event, state) do
    {y, m} = shift_month(state.calendar_year, state.calendar_month, 1)
    %{state | calendar_year: y, calendar_month: m}
  end

  def handle_event({:select_date, %Date{} = date}, _event, state) do
    %{
      state
      | selected_date: date,
        calendar_year: date.year,
        calendar_month: date.month
    }
  end

  def handle_event(:rich_link_clicked, _event, state) do
    %{state | rich_link_clicks: state.rich_link_clicks + 1}
  end

  def handle_event(:app_name_changed, %{data: %{text: text}}, state) do
    %{state | app_name: text}
  end

  def handle_event(:app_icon_changed, %{data: %{text: text}}, state) do
    %{state | app_icon: text}
  end

  def handle_event({:set_app_icon, spec}, _event, state) when is_binary(spec) do
    %{state | app_icon: spec}
  end

  def handle_event(:scratchpad_changed, %{data: %{text: text}}, state) do
    %{state | scratchpad: text, scratchpad_status: "Unsaved changes"}
  end

  def handle_event(:save_scratchpad, _event, state) do
    persist_scratchpad(state.store, state.scratchpad)
    %{state | scratchpad_status: "Saved to DETS"}
  end

  def handle_event(:clear_scratchpad, _event, state) do
    persist_scratchpad(state.store, "")
    %{state | scratchpad: "", scratchpad_status: "Cleared"}
  end

  def handle_event(:plugin_device_info, _event, state) do
    log =
      case DeviceInfo.info(state.plugin_channel) do
        {:ok, info} ->
          "DeviceInfo: #{info.os} (#{info.platform}/#{info.arch}, #{info.locale}, dark=#{info.dark_mode})"

        {:error, reason} ->
          "DeviceInfo error: #{inspect(reason)}"
      end

    %{state | plugin_calls: state.plugin_calls + 1, plugin_log: log}
  end

  def handle_event(:plugin_haptic, _event, state) do
    log =
      case Haptics.impact(state.plugin_channel, :medium) do
        :ok -> "Haptics: impact(:medium) triggered"
        {:error, reason} -> "Haptics error: #{inspect(reason)}"
      end

    %{state | plugin_calls: state.plugin_calls + 1, plugin_log: log}
  end

  def handle_event(:plugin_secret_put, _event, state) do
    {vault_status, log} =
      case SecureStorage.put(state.plugin_channel, "api_token", "vtr_live_9821") do
        :ok -> {"Saved", "SecureStorage: saved api_token"}
        {:error, reason} -> {state.vault_status, "SecureStorage put error: #{inspect(reason)}"}
      end

    %{state | plugin_calls: state.plugin_calls + 1, vault_status: vault_status, plugin_log: log}
  end

  def handle_event(:plugin_secret_get, _event, state) do
    {vault_status, log} =
      case SecureStorage.get(state.plugin_channel, "api_token") do
        {:ok, val} -> {"Saved", "SecureStorage: api_token = #{inspect(val)}"}
        {:error, :not_found} -> {"Empty", "SecureStorage: api_token not found (Empty)"}
        {:error, reason} -> {state.vault_status, "SecureStorage get error: #{inspect(reason)}"}
      end

    %{state | plugin_calls: state.plugin_calls + 1, vault_status: vault_status, plugin_log: log}
  end

  def handle_event(:plugin_biometrics, _event, state) do
    log =
      case Biometrics.authenticate(state.plugin_channel, "Unlock Vitro Vault") do
        {:ok, :authenticated} -> "Biometrics: authenticated (Unlock Vitro Vault)"
        {:error, reason} -> "Biometrics: #{inspect(reason)}"
      end

    %{state | plugin_calls: state.plugin_calls + 1, plugin_log: log}
  end

  def handle_event(:plugin_share, _event, state) do
    log =
      case Share.share_text(state.plugin_channel, "Built with Vitro!") do
        :ok -> ~s(Share: shared "Built with Vitro!")
        {:error, reason} -> "Share error: #{inspect(reason)}"
      end

    %{state | plugin_calls: state.plugin_calls + 1, plugin_log: log}
  end

  def handle_event(:plugin_emit_event, _event, state) do
    :ok =
      Transport.Memory.emit_event(
        state.plugin_transport,
        "biometrics",
        "state_changed",
        %{"enrolled" => true}
      )

    %{
      state
      | plugin_calls: state.plugin_calls + 1,
        plugin_log: "Emitted biometrics.state_changed"
    }
  end

  def handle_event(:toggle_stress, _event, state) do
    cancel_stress_timer(state.stress_timer_ref)

    if state.stress_running do
      %{state | stress_running: false, stress_timer_ref: nil}
    else
      ref = Process.send_after(self(), :stress_tick, 16)
      %{state | stress_running: true, stress_timer_ref: ref}
    end
  end

  def handle_event({:set_stress_count, count}, _event, state)
      when count in @stress_counts do
    particles = resize_particles(state.stress_particles, count)
    %{state | stress_particle_count: count, stress_particles: particles}
  end

  def handle_event(:burst_async_tasks, _event, state) do
    async_runner = ensure_async_runner(state.async_runner)
    burst_id = state.async_burst_id + 1
    runtime_pid = self()
    total = @stress_burst_total

    spawn(fn ->
      ref = Process.monitor(runtime_pid)
      t0 = System.monotonic_time(:microsecond)

      Enum.each(1..total, fn idx ->
        {:ok, _tok} =
          Async.run(async_runner, {:stress_task, burst_id, idx}, self(), fn ->
            compute_async_work(idx)
          end)
      end)

      collect_async_burst(total, 0, burst_id, runtime_pid, ref, t0)
    end)

    %{
      state
      | async_runner: async_runner,
        async_burst_id: burst_id,
        async_total: total,
        async_completed: 0,
        async_running?: true,
        async_elapsed_ms: 0.0
    }
  end

  def handle_event(_tag, _event, state), do: state

  @impl true
  def handle_info(:tick, state) do
    if state.auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    beam = sample_beam()

    %{
      state
      | beam: beam,
        ram_history: push_sample(state.ram_history, beam.ram_mb)
    }
  end

  def handle_info({:component_restarted, :resilient_worker}, state) do
    next_count = state.crash_recoveries + 1

    %{
      state
      | crash_recoveries: next_count,
        last_recovery_msg:
          "OTP DynamicSupervisor healed ResilientWorker (recovery ##{next_count})"
    }
  end

  def handle_info(:stress_tick, state) do
    if state.stress_running and state.active_tab == :stress do
      ref = Process.send_after(self(), :stress_tick, 16)

      %{
        state
        | stress_timer_ref: ref,
          stress_frame: state.stress_frame + 1,
          stress_phase: state.stress_phase + 0.14,
          stress_particles: step_particles(state.stress_particles)
      }
    else
      %{state | stress_timer_ref: nil}
    end
  end

  def handle_info({:stress_async_progress, burst_id, completed, elapsed_ms}, state) do
    if burst_id == state.async_burst_id do
      %{
        state
        | async_completed: completed,
          async_elapsed_ms: elapsed_ms,
          async_running?: completed < state.async_total
      }
    else
      state
    end
  end

  def handle_info({:vitro_channel_event, plugin, event_name, payload}, state) do
    %{
      state
      | plugin_log: "Event #{plugin}.#{event_name}: #{inspect(payload)}"
    }
  end

  def handle_info(_msg, state), do: state

  ## GPU 2D Canvas Sparkline Builder

  defp build_ram_sparkline(history, width, height, theme) do
    samples = if history == [], do: [1.0], else: history
    count = length(samples)
    pad = 12.0
    plot_w = max(40.0, width - pad * 2.0)
    plot_h = max(30.0, height - pad * 2.0)

    min_v = Enum.min(samples)
    max_v = Enum.max(samples)
    span = max(2.0, (max_v - min_v) * 1.4)
    base_v = min_v - span * 0.2

    {:rgba, pr, pg, pb, _pa} = Theme.color(theme, :primary)
    bg = Theme.color(theme, :background)
    grid_color = Theme.color(theme, :surface_alt)
    bar_color = {:rgba, pr, pg, pb, 95}
    line_color = {:rgba, pr, pg, pb, 255}
    glow_color = {:rgba, pr, pg, pb, 70}

    cmds = Canvas.new() |> Canvas.clear(bg)

    cmds =
      Enum.reduce(0..3, cmds, fn step, acc ->
        gy = pad + plot_h * (step / 3.0)
        Canvas.fill_rounded_rect(acc, pad, gy, plot_w, 1.5, 0.75, grid_color)
      end)

    slot_w = plot_w / max(1, count)
    bar_w = max(3.0, slot_w * 0.58)

    points =
      samples
      |> Enum.with_index()
      |> Enum.map(fn {val, idx} ->
        norm = clamp((val - base_v) / span, 0.08, 0.96)
        cx = pad + slot_w * idx + slot_w * 0.5
        cy = pad + plot_h * (1.0 - norm)
        bar_h = max(4.0, plot_h * norm)
        {cx, cy, pad + plot_h - bar_h, bar_h}
      end)

    cmds =
      Enum.reduce(points, cmds, fn {cx, _cy, bar_y, bar_h}, acc ->
        bx = cx - bar_w * 0.5
        Canvas.fill_rounded_rect(acc, bx, bar_y, bar_w, bar_h, 3.0, bar_color)
      end)

    cmds =
      points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.reduce(cmds, fn [{x1, y1, _, _}, {x2, y2, _, _}], acc ->
        Canvas.stroke_line(acc, x1, y1, x2, y2, 2.2, line_color)
      end)

    {last_x, last_y, _, _} = List.last(points)

    cmds
    |> Canvas.fill_circle(last_x, last_y, 7.5, glow_color)
    |> Canvas.fill_circle(last_x, last_y, 3.8, line_color)
    |> Canvas.to_binary()
  end

  ## GPU 2D Canvas 60 FPS Particle & Sine-Wave Visualizer

  defp build_stress_canvas(particles, phase, width, height, theme) do
    {:rgba, pr, pg, pb, _pa} = Theme.color(theme, :primary)
    {:rgba, sr, sg, sb, _sa} = secondary_gradient_stop(Theme.color(theme, :primary))

    bg = {:rgba, 9, 14, 28, 255}
    grid_color = {:rgba, 51, 65, 85, 65}
    axis_color = {:rgba, 71, 85, 105, 120}

    cmds = Canvas.new() |> Canvas.clear(bg)

    # Coordinate grid
    cmds =
      Enum.reduce(1..7, cmds, fn col, acc ->
        gx = width * (col / 8.0)
        Canvas.stroke_line(acc, gx, 0.0, gx, height, 1.0, grid_color)
      end)

    cmds =
      Enum.reduce(1..4, cmds, fn row, acc ->
        gy = height * (row / 5.0)
        color = if(row == 2 or row == 3, do: axis_color, else: grid_color)
        Canvas.stroke_line(acc, 0.0, gy, width, gy, 1.0, color)
      end)

    # Animated dual glowing sine waves
    mid_y = height * 0.5
    amp = height * 0.24
    segments = 56
    two_pi = 2.0 * :math.pi()

    wave_points =
      for i <- 0..segments do
        t = i / segments
        x = t * width

        y1 =
          mid_y +
            :math.sin(t * two_pi * 2.2 + phase) * amp +
            :math.cos(t * two_pi * 1.1 - phase * 0.65) * (amp * 0.34)

        y2 =
          mid_y +
            :math.sin(t * two_pi * 1.5 - phase * 0.85 + 1.2) * (amp * 0.72)

        {x, y1, y2}
      end

    glow_wave = {:rgba, pr, pg, pb, 55}
    core_wave = {:rgba, pr, pg, pb, 235}
    harmonic_wave = {:rgba, sr, sg, sb, 145}

    cmds =
      wave_points
      |> Enum.chunk_every(2, 1, :discard)
      |> Enum.reduce(cmds, fn [{x1, y1a, y1b}, {x2, y2a, y2b}], acc ->
        acc
        |> Canvas.stroke_line(x1, y1b, x2, y2b, 1.5, harmonic_wave)
        |> Canvas.stroke_line(x1, y1a, x2, y2a, 5.5, glow_wave)
        |> Canvas.stroke_line(x1, y1a, x2, y2a, 2.2, core_wave)
      end)

    # Scale normalized particles to canvas dimensions
    scaled =
      Enum.map(particles, fn {nx, ny, _vx, _vy, r, kind} ->
        px = clamp(nx * width, r + 2.0, max(r + 2.0, width - r - 2.0))
        py = clamp(ny * height, r + 2.0, max(r + 2.0, height - r - 2.0))
        {px, py, r, kind}
      end)

    max_dist = if(width < 420.0, do: 62.0, else: 76.0)
    max_dist_sq = max_dist * max_dist

    cmds = draw_constellations(scaled, max_dist_sq, {pr, pg, pb}, cmds)

    cmds =
      Enum.reduce(scaled, cmds, fn {px, py, r, kind}, acc ->
        {cr, cg, cb} =
          case kind do
            0 -> {pr, pg, pb}
            1 -> {sr, sg, sb}
            _ -> {56, 230, 185}
          end

        acc
        |> Canvas.fill_circle(px, py, r * 2.3, {:rgba, cr, cg, cb, 55})
        |> Canvas.fill_circle(px, py, r, {:rgba, cr, cg, cb, 235})
        |> Canvas.fill_circle(px, py, max(1.2, r * 0.42), {:rgba, 255, 255, 255, 200})
      end)

    Canvas.to_binary(cmds)
  end

  defp draw_constellations([], _max_sq, _rgb, cmds), do: cmds

  defp draw_constellations([{x1, y1, _r, _kind} | rest], max_sq, rgb, cmds) do
    cmds = draw_constellation_pairs(rest, x1, y1, max_sq, rgb, cmds)
    draw_constellations(rest, max_sq, rgb, cmds)
  end

  defp draw_constellation_pairs([], _x1, _y1, _max_sq, _rgb, cmds), do: cmds

  defp draw_constellation_pairs(
         [{x2, y2, _r, _kind} | rest],
         x1,
         y1,
         max_sq,
         {pr, pg, pb} = rgb,
         cmds
       ) do
    dx = x1 - x2
    dy = y1 - y2
    d2 = dx * dx + dy * dy

    cmds =
      if d2 < max_sq do
        alpha = trunc((1.0 - d2 / max_sq) * 145.0) |> max(16) |> min(145)
        Canvas.stroke_line(cmds, x1, y1, x2, y2, 1.0, {:rgba, pr, pg, pb, alpha})
      else
        cmds
      end

    draw_constellation_pairs(rest, x1, y1, max_sq, rgb, cmds)
  end

  ## O(1) Virtualized 100,000-Row Dataset Engine

  defp dataset_count(:all), do: @total_rows
  defp dataset_count(tuple) when is_tuple(tuple), do: tuple_size(tuple)

  defp build_dataset_fetch_fn(%{filtered_indices: :all, data_sort_by: col, data_sort_dir: dir}) do
    fn display_idx ->
      raw_idx = sorted_raw_index(display_idx, col, dir)
      row_at(raw_idx)
    end
  end

  defp build_dataset_fetch_fn(%{filtered_indices: indices, data_sort_by: col, data_sort_dir: dir})
       when is_tuple(indices) do
    total = tuple_size(indices)

    if col == :id do
      fn display_idx ->
        pos = if dir == :desc, do: total - 1 - display_idx, else: display_idx
        row_at(elem(indices, pos))
      end
    else
      # Filtered result sets are materialized on sort only for the visible fetch wrapper
      rows =
        for i <- 0..(total - 1), reduce: [] do
          acc -> [row_at(elem(indices, i)) | acc]
        end
        |> Enum.reverse()
        |> Advanced.sort_rows(col, dir)
        |> List.to_tuple()

      fn display_idx -> elem(rows, display_idx) end
    end
  end

  defp sorted_raw_index(display_idx, :id, :asc), do: display_idx
  defp sorted_raw_index(display_idx, :id, :desc), do: @total_rows - 1 - display_idx

  defp sorted_raw_index(display_idx, :service, dir) do
    # 12 services are ordered alphabetically; raw_idx = k * 12 + residue
    svc_count = tuple_size(@services)
    target_rank = div(display_idx * svc_count, @total_rows)

    {residue, offset_in_bucket} =
      find_service_bucket(display_idx, target_rank, svc_count, dir)

    offset_in_bucket * svc_count + residue
  end

  defp sorted_raw_index(display_idx, col, dir) when col in [:latency, :status] do
    # latency = 5 + rem(idx * 37 + 13, 240); gcd(37, 240) == 1 so every 240-row block
    # contains each latency value 5..244 exactly once.
    block_size = 240
    # 416 full blocks * 240 = 99,840; remainder = 160
    full_blocks = div(@total_rows, block_size)

    # Order residues by latency (0..239 -> latency 5..244)
    {residue, offset_in_bucket} =
      find_latency_bucket(display_idx, full_blocks, block_size, dir)

    # Solve (idx * 37 + 13) ≡ residue (mod 240), where 37^-1 ≡ 13 (mod 240)
    idx_mod = rem((residue - 13 + block_size) * 13, block_size)
    offset_in_bucket * block_size + idx_mod
  end

  defp find_service_bucket(display_idx, approx_rank, svc_count, dir) do
    # Count how many raw indices 0..99_999 have rem(idx, 12) == r:
    # r < rem(100_000, 12) (= 4) have 8334 rows, r >= 4 have 8333 rows.
    rem_tail = rem(@total_rows, svc_count)
    base_len = div(@total_rows, svc_count)

    ordered_residues =
      if dir == :asc do
        Enum.to_list(0..(svc_count - 1))
      else
        Enum.to_list((svc_count - 1)..0//-1)
      end

    _ = approx_rank

    locate_in_buckets(ordered_residues, display_idx, fn r ->
      if r < rem_tail, do: base_len + 1, else: base_len
    end)
  end

  defp find_latency_bucket(display_idx, full_blocks, block_size, dir) do
    # Tail indices 99_840..99_999 (count 160) contribute 1 extra row for their residues
    ordered_residues =
      if dir == :asc do
        Enum.to_list(0..(block_size - 1))
      else
        Enum.to_list((block_size - 1)..0//-1)
      end

    locate_in_buckets(ordered_residues, display_idx, fn lat_res ->
      idx_mod = rem((lat_res - 13 + block_size) * 13, block_size)
      if full_blocks * block_size + idx_mod < @total_rows, do: full_blocks + 1, else: full_blocks
    end)
  end

  defp locate_in_buckets([r | rest], remaining, size_fn) do
    bucket_size = size_fn.(r)

    if remaining < bucket_size do
      {r, remaining}
    else
      locate_in_buckets(rest, remaining - bucket_size, size_fn)
    end
  end

  defp row_at(raw_idx) do
    service = elem(@services, rem(raw_idx, tuple_size(@services)))
    latency = 5 + rem(raw_idx * 37 + 13, 240)

    status =
      cond do
        latency < 80 -> "healthy"
        latency < 180 -> "degraded"
        true -> "critical"
      end

    %{
      id: raw_idx + 1,
      service: service,
      latency: latency,
      status: status
    }
  end

  defp compute_filtered_indices(query) do
    needle = String.downcase(String.trim(query))

    if needle == "" do
      :all
    else
      matching_svc =
        for r <- 0..(tuple_size(@services) - 1),
            String.contains?(elem(@services, r), needle),
            into: MapSet.new(),
            do: r

      matching_statuses =
        ["healthy", "degraded", "critical"]
        |> Enum.filter(&String.contains?(&1, needle))
        |> MapSet.new()

      check_id? = String.match?(needle, ~r/^\d+$/)

      0..(@total_rows - 1)
      |> Enum.reduce([], fn idx, acc ->
        svc_match = MapSet.member?(matching_svc, rem(idx, 12))

        lat = 5 + rem(idx * 37 + 13, 240)

        status =
          cond do
            lat < 80 -> "healthy"
            lat < 180 -> "degraded"
            true -> "critical"
          end

        status_match = MapSet.member?(matching_statuses, status)
        id_match = check_id? and String.contains?(Integer.to_string(idx + 1), needle)

        if svc_match or status_match or id_match do
          [idx | acc]
        else
          acc
        end
      end)
      |> Enum.reverse()
      |> List.to_tuple()
    end
  end

  defp status_variant("healthy"), do: :success
  defp status_variant("degraded"), do: :warning
  defp status_variant(_), do: :danger

  ## Theme, Store, Telemetry, and Formatting Helpers

  defp build_theme(mode, {:rgba, r, g, b, _a} = primary) do
    base = Theme.for_mode(mode)
    primary_text = contrast_text_for(primary)

    palette_overrides =
      case mode do
        :dark ->
          %{
            background: {:rgba, 11, 17, 32, 255},
            surface: {:rgba, 19, 28, 49, 255},
            surface_alt: {:rgba, 30, 41, 59, 255},
            border: {:rgba, 51, 65, 85, 255},
            text: {:rgba, 248, 250, 252, 255},
            text_muted: {:rgba, 168, 184, 206, 255},
            primary: primary,
            primary_text: primary_text,
            focus_ring: primary
          }

        :light ->
          %{
            primary: primary,
            primary_text: primary_text,
            focus_ring: primary
          }
      end

    theme = Theme.merge(base, colors: palette_overrides)
    accent_soft = {:rgba, r, g, b, 38}
    {theme, accent_soft}
  end

  defp contrast_text_for(bg) do
    dark_slate = {:rgba, 11, 17, 32, 255}
    white = {:rgba, 255, 255, 255, 255}

    if Accessibility.contrast_ratio(dark_slate, bg) >= Accessibility.contrast_ratio(white, bg) do
      dark_slate
    else
      white
    end
  end

  defp secondary_gradient_stop({:rgba, r, g, b, a}) do
    {:rgba, min(255, r + 42), max(0, g - 35), min(255, b + 48), a}
  end

  defp attach_telemetry(owner_pid, profiler_ets) do
    handler_id = {__MODULE__, owner_pid}

    _ =
      Telemetry.attach(
        handler_id,
        [[:vitro, :frame, :stop], [:vitro, :component, :restart]],
        fn event_name, measurements, metadata, _config ->
          if Process.alive?(owner_pid) do
            case event_name do
              [:vitro, :frame, :stop] ->
                if self() == owner_pid do
                  try do
                    case :ets.lookup(profiler_ets, :profiler) do
                      [{:profiler, prof}] ->
                        updated = Profiler.record_frame(prof, measurements)
                        :ets.insert(profiler_ets, {:profiler, updated})
                        :ets.insert(profiler_ets, {:latest_frame, measurements})

                      _ ->
                        :ok
                    end
                  rescue
                    ArgumentError -> :ok
                  end
                end

              [:vitro, :component, :restart] ->
                if self() == owner_pid do
                  send(owner_pid, {:component_restarted, Map.get(metadata, :component_id)})
                end
            end
          else
            _ = Telemetry.detach(handler_id)
          end
        end
      )

    handler_id
  end

  defp read_profiler(profiler_ets) do
    case :ets.lookup(profiler_ets, :profiler) do
      [{:profiler, prof}] -> prof
      _ -> Profiler.new()
    end
  rescue
    ArgumentError -> Profiler.new()
  end

  defp read_latest_frame(profiler_ets) do
    case :ets.lookup(profiler_ets, :latest_frame) do
      [{:latest_frame, meas}] when is_map(meas) ->
        reconcile_us = Map.get(meas, :reconcile_us, 0)
        layout_us = Map.get(meas, :layout_us, 0)
        encode_us = Map.get(meas, :encode_us, 0)
        driver_us = Map.get(meas, :driver_us, 0)
        total_us = Map.get(meas, :total_us, reconcile_us + layout_us + encode_us + driver_us)

        %{
          total_us: total_us,
          reconcile_us: reconcile_us,
          layout_us: layout_us,
          encode_us: encode_us,
          driver_us: driver_us
        }

      _ ->
        %{total_us: 0, reconcile_us: 0, layout_us: 0, encode_us: 0, driver_us: 0}
    end
  rescue
    ArgumentError ->
      %{total_us: 0, reconcile_us: 0, layout_us: 0, encode_us: 0, driver_us: 0}
  end

  defp start_plugin_channel do
    handlers = %{
      Haptics.plugin_name() => Haptics.memory_handler(),
      SecureStorage.plugin_name() => SecureStorage.memory_handler(),
      Biometrics.plugin_name() => Biometrics.memory_handler(),
      Share.plugin_name() => Share.memory_handler(),
      DeviceInfo.plugin_name() => DeviceInfo.memory_handler()
    }

    {:ok, transport} = Transport.Memory.start_link(handlers: handlers)
    {:ok, channel} = Channel.start_link(transport: transport)
    :ok = Channel.subscribe(channel, "biometrics", "state_changed", self())
    {transport, channel}
  end

  defp start_store(nil) do
    {:ok, pid} = Store.start_link([])
    pid
  end

  defp start_store(path) when is_binary(path) do
    case Store.start_link(path: path) do
      {:ok, pid} ->
        pid

      {:error, _reason} ->
        {:ok, mem_pid} = Store.start_link([])
        mem_pid
    end
  end

  defp persist_scratchpad(nil, _text), do: :ok

  defp persist_scratchpad(store, text) do
    Store.put(store, @scratchpad_key, text)
    Store.sync(store)
  catch
    :exit, _ -> :ok
  end

  defp format_store_label(nil), do: "in-memory ETS"
  defp format_store_label(path), do: Path.basename(path)

  defp sample_beam do
    mem = :erlang.memory()
    {uptime_ms, _} = :erlang.statistics(:wall_clock)

    %{
      otp_release: to_string(:erlang.system_info(:otp_release)),
      ram_mb: Float.round(mem[:total] / 1_048_576, 1),
      total_bytes: mem[:total],
      proc_bytes: Keyword.get(mem, :processes, 0),
      ets_bytes: Keyword.get(mem, :ets, 0),
      bin_bytes: Keyword.get(mem, :binary, 0),
      code_bytes: Keyword.get(mem, :code, 0),
      processes: length(Process.list()),
      schedulers: :erlang.system_info(:schedulers_online),
      uptime_str: format_uptime(div(uptime_ms, 1_000))
    }
  end

  defp seed_ram_history(ram_mb, count) do
    for i <- 0..(count - 1) do
      Float.round(max(1.0, ram_mb - (count - 1 - i) * 0.03), 2)
    end
  end

  defp push_sample(history, val) do
    Enum.take(history ++ [val], -@history_limit)
  end

  defp format_uptime(secs) when secs < 60, do: "#{secs}s"

  defp format_uptime(secs) when secs < 3_600 do
    "#{div(secs, 60)}m #{rem(secs, 60)}s"
  end

  defp format_uptime(secs) do
    "#{div(secs, 3_600)}h #{div(rem(secs, 3_600), 60)}m"
  end

  defp format_count(n) when is_integer(n) do
    n
    |> Integer.to_string()
    |> String.reverse()
    |> String.replace(~r/(\d{3})(?=\d)/, "\\1,")
    |> String.reverse()
  end

  defp shift_month(year, 1, -1), do: {year - 1, 12}
  defp shift_month(year, month, -1), do: {year, month - 1}
  defp shift_month(year, 12, 1), do: {year + 1, 1}
  defp shift_month(year, month, 1), do: {year, month + 1}

  defp normalize_viewport({w, h}) when is_number(w) and is_number(h), do: {w * 1.0, h * 1.0}
  defp normalize_viewport(_), do: {1120.0, 720.0}

  defp mobile_content_height(:live), do: 816.0
  defp mobile_content_height(:form), do: 1200.0
  defp mobile_content_height(:otp), do: 780.0
  defp mobile_content_height(:stress), do: 720.0
  defp mobile_content_height(_), do: 580.0

  defp parse_env_tab("live"), do: :live
  defp parse_env_tab("data"), do: :data
  defp parse_env_tab("form"), do: :form
  defp parse_env_tab("otp"), do: :otp
  defp parse_env_tab("stress"), do: :stress
  defp parse_env_tab(_), do: :live

  defp format_gc_delta(kb) when abs(kb) < 0.05, do: "0.0 KB"
  defp format_gc_delta(kb), do: "-#{:erlang.float_to_binary(kb * 1.0, decimals: 1)} KB"

  defp fmt_us_ms(us) when is_number(us) do
    :erlang.float_to_binary(us / 1_000.0, decimals: 2) <> " ms"
  end

  defp fmt_ms_value(ms) when is_number(ms) do
    :erlang.float_to_binary(ms * 1.0, decimals: 1) <> " ms"
  end

  defp display_app_name(name) when is_binary(name) do
    if String.trim(name) == "", do: "Vitro Showcase", else: name
  end

  defp display_app_name(_), do: "Vitro Showcase"

  defp effective_app_icon(icon) when is_binary(icon) do
    trimmed = String.trim(icon)
    if trimmed == "", do: "default", else: trimmed
  end

  defp effective_app_icon(_), do: "default"

  defp format_kb(bytes) when is_integer(bytes) do
    :erlang.float_to_binary(bytes / 1_024.0, decimals: 1)
  end

  defp cancel_stress_timer(nil), do: :ok

  defp cancel_stress_timer(ref) when is_reference(ref) do
    Process.cancel_timer(ref, async: false, info: false)
    :ok
  end

  defp generate_particles(count, seed_offset \\ 0) when count >= 0 do
    for idx <- 1..max(1, count), count > 0 do
      i = idx + seed_offset
      nx = 0.06 + rem(i * 73 + 19, 88) / 100.0
      ny = 0.08 + rem(i * 47 + 31, 84) / 100.0
      angle = i * 2.399963229728653
      speed = 0.0038 + rem(i * 17, 5) * 0.0012
      vx = :math.cos(angle) * speed
      vy = :math.sin(angle) * speed * 1.4
      r = 2.4 + rem(i, 4) * 0.65
      kind = rem(i, 3)
      {nx, ny, vx, vy, r, kind}
    end
  end

  defp resize_particles(particles, target_count) do
    cur = length(particles)

    cond do
      cur == target_count -> particles
      cur > target_count -> Enum.take(particles, target_count)
      true -> particles ++ generate_particles(target_count - cur, cur)
    end
  end

  defp step_particles(particles) do
    Enum.map(particles, fn {nx, ny, vx, vy, r, kind} ->
      nx1 = nx + vx
      ny1 = ny + vy

      {nx2, vx2} =
        cond do
          nx1 <= 0.025 -> {0.025 + (0.025 - nx1), abs(vx)}
          nx1 >= 0.975 -> {0.975 - (nx1 - 0.975), -abs(vx)}
          true -> {nx1, vx}
        end

      {ny2, vy2} =
        cond do
          ny1 <= 0.03 -> {0.03 + (0.03 - ny1), abs(vy)}
          ny1 >= 0.97 -> {0.97 - (ny1 - 0.97), -abs(vy)}
          true -> {ny1, vy}
        end

      {nx2, ny2, vx2, vy2, r, kind}
    end)
  end

  defp ensure_async_runner(pid) when is_pid(pid) do
    if Process.alive?(pid) do
      pid
    else
      {:ok, new_pid} = Async.start_link()
      new_pid
    end
  end

  defp ensure_async_runner(_), do: elem(Async.start_link(), 1)

  defp compute_async_work(idx) do
    Enum.reduce(1..350, idx, fn x, acc ->
      Bitwise.bxor(acc * 31 + x, Bitwise.bsr(acc, 3))
    end)
  end

  defp collect_async_burst(total, completed, _burst_id, _runtime_pid, ref, _t0)
       when completed >= total do
    Process.demonitor(ref, [:flush])
    :ok
  end

  defp collect_async_burst(total, completed, burst_id, runtime_pid, ref, t0) do
    receive do
      {:vitro_async, {:stress_task, ^burst_id, _idx}, _token, _outcome} ->
        next_completed = completed + 1

        if next_completed == total or rem(next_completed, 50) == 0 do
          elapsed_ms = (System.monotonic_time(:microsecond) - t0) / 1_000.0
          send(runtime_pid, {:stress_async_progress, burst_id, next_completed, elapsed_ms})
        end

        collect_async_burst(total, next_completed, burst_id, runtime_pid, ref, t0)

      {:DOWN, ^ref, :process, ^runtime_pid, _reason} ->
        :ok
    after
      10_000 ->
        Process.demonitor(ref, [:flush])
        :ok
    end
  end

  defp clamp(val, min_v, _max_v) when val < min_v, do: min_v
  defp clamp(val, _min_v, max_v) when val > max_v, do: max_v
  defp clamp(val, _min_v, _max_v), do: val
end
