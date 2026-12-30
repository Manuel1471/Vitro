defmodule VitroMobileApp do
  @moduledoc """
  Native iPhone 17 Pro (`402 x 874`) dark-mode showcase application for Vitro's
  iOS UIKit Simulator bridge.

  Run on the iOS Simulator with:

      mix vitro.ios examples/ios_mobile_app.exs
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Theme
  alias Vitro.Widgets

  @accents [
    {:sky, "Sky", {:rgba, 14, 165, 233, 255}, {:rgba, 14, 165, 233, 40}},
    {:indigo, "Indigo", {:rgba, 99, 102, 241, 255}, {:rgba, 99, 102, 241, 40}},
    {:emerald, "Emerald", {:rgba, 16, 185, 129, 255}, {:rgba, 16, 185, 129, 40}},
    {:rose, "Rose", {:rgba, 244, 63, 94, 255}, {:rgba, 244, 63, 94, 40}}
  ]

  @tabs [
    {:tasks, "Tasks"},
    {:beam, "BEAM"},
    {:gestures, "Gestures"}
  ]

  @impl true
  def init(opts) do
    auto_refresh = Keyword.get(opts, :auto_refresh, true)

    if auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    %{
      active_tab: :tasks,
      accent: :sky,
      draft_task: "",
      next_task_id: 6,
      tasks: [
        %{id: 1, title: "Connect UIKit TCP v1 bridge", done: true},
        %{id: 2, title: "Render Flexbox layout via CoreText", done: true},
        %{id: 3, title: "Tap any checklist row to toggle", done: false},
        %{id: 4, title: "Inspect live BEAM telemetry cards", done: false},
        %{id: 5, title: "Switch accent colors in Gestures", done: false}
      ],
      count: 0,
      gc_count: 0,
      last_gc_kb: 0.0,
      auto_refresh: auto_refresh,
      beam: sample_beam()
    }
  end

  @impl true
  def render(state) do
    {theme, accent_soft} = build_theme(state.accent)

    window(
      [
        key: :ios_window,
        title: "Vitro iOS",
        width: 402,
        height: 874,
        direction: :column,
        padding: {64.0, 16.0, 30.0, 16.0},
        gap: 12.0,
        background_color: Theme.color(theme, :background)
      ],
      [
        render_header(state, theme),
        Widgets.divider(key: :header_divider, theme: theme),
        render_tab_body(state, theme, accent_soft),
        render_tab_bar(state, theme)
      ]
    )
  end

  defp render_header(state, theme) do
    tab_label =
      Enum.find_value(@tabs, "Tasks", fn {id, label} ->
        if id == state.active_tab, do: label
      end)

    row(
      [
        key: :ios_header,
        align: :center,
        justify: :space_between
      ],
      [
        column([key: :header_titles, gap: 2.0], [
          text("Vitro iOS",
            key: :header_title,
            font_size: 24.0,
            font_weight: :bold,
            color: Theme.color(theme, :text)
          ),
          text("100% Pure Elixir • UIKit Native",
            key: :header_subtitle,
            font_size: 12.0,
            color: Theme.color(theme, :text_muted)
          )
        ]),
        Widgets.badge(tab_label,
          key: :active_tab_badge,
          variant: :primary,
          padding: {5.0, 12.0},
          theme: theme
        )
      ]
    )
  end

  defp render_tab_body(%{active_tab: :tasks} = state, theme, accent_soft) do
    total = length(state.tasks)
    done_count = Enum.count(state.tasks, & &1.done)
    ratio = if total > 0, do: done_count / total, else: 0.0
    pct = round(ratio * 100)

    column(
      [
        key: :tasks_screen,
        flex_grow: 1.0,
        gap: 12.0
      ],
      [
        Widgets.card(
          [
            key: :tasks_progress_card,
            padding: 14.0,
            gap: 8.0,
            border_radius: 16.0,
            theme: theme
          ],
          [
            row([key: :progress_header, align: :center, justify: :space_between], [
              text("Checklist Progress",
                key: :progress_title,
                font_size: 14.0,
                font_weight: :semibold,
                color: Theme.color(theme, :text)
              ),
              text("#{done_count}/#{total} (#{pct}%)",
                key: :progress_count,
                font_size: 13.0,
                font_weight: :semibold,
                color: Theme.color(theme, :primary)
              )
            ]),
            Widgets.progress(ratio,
              key: :tasks_progress_bar,
              width: 342.0,
              height: 8.0,
              variant: :primary,
              theme: theme
            )
          ]
        ),
        row(
          [
            key: :add_task_row,
            height: 44.0,
            gap: 8.0,
            align: :center
          ],
          [
            text_input(
              key: :new_task_input,
              value: state.draft_task,
              placeholder: "Add a mobile task...",
              flex_grow: 1.0,
              height: 44.0,
              padding: {0.0, 12.0},
              font_size: 15.0,
              color: Theme.color(theme, :text),
              placeholder_color: Theme.color(theme, :text_muted),
              background_color: Theme.color(theme, :surface),
              border_color: Theme.color(theme, :border),
              border_width: 1.0,
              border_radius: 12.0,
              on_change: :draft_changed
            ),
            Widgets.button("+ Add",
              key: :add_task_btn,
              variant: :primary,
              height: 44.0,
              padding: {0.0, 16.0},
              border_radius: 12.0,
              on_click: :add_task,
              theme: theme
            )
          ]
        ),
        scroll_view(
          [
            key: :tasks_scroll,
            flex_grow: 1.0,
            direction: :column,
            gap: 8.0,
            content_width: 370.0,
            content_height: max(320.0, total * 62.0),
            show_scrollbars: true,
            clip: true
          ],
          render_task_rows(state.tasks, theme, accent_soft)
        )
      ]
    )
  end

  defp render_tab_body(%{active_tab: :beam} = state, theme, accent_soft) do
    snap = state.beam
    total_mem = max(1, snap.total_bytes)

    column(
      [
        key: :beam_screen,
        flex_grow: 1.0,
        gap: 10.0
      ],
      [
        row([key: :beam_status_row, align: :center, justify: :space_between], [
          text("OTP #{snap.otp_release} • Live 1s Refresh",
            key: :beam_otp_label,
            font_size: 13.0,
            font_weight: :semibold,
            color: Theme.color(theme, :text_muted)
          ),
          Widgets.badge("LIVE",
            key: :beam_live_badge,
            variant: :success,
            theme: theme
          )
        ]),
        row([key: :beam_row_1, gap: 10.0], [
          metric_card(
            :ram,
            "Total RAM",
            "#{snap.ram_mb} MB",
            "BEAM Allocated",
            theme,
            accent_soft
          ),
          metric_card(
            :procs,
            "Processes",
            "#{snap.processes}",
            "of #{snap.process_limit}",
            theme,
            accent_soft
          )
        ]),
        row([key: :beam_row_2, gap: 10.0], [
          metric_card(
            :scheds,
            "Schedulers",
            "#{snap.schedulers}",
            "Online Cores",
            theme,
            accent_soft
          ),
          metric_card(
            :uptime,
            "Uptime",
            snap.uptime_str,
            "Node Wall Time",
            theme,
            accent_soft
          )
        ]),
        Widgets.card(
          [
            key: :beam_pools_card,
            padding: 14.0,
            gap: 8.0,
            border_radius: 16.0,
            theme: theme
          ],
          [
            text("Memory Distribution",
              key: :pools_title,
              font_size: 14.0,
              font_weight: :semibold,
              color: Theme.color(theme, :text)
            ),
            pool_bar(:procs_pool, "Processes", snap.proc_bytes, total_mem, :primary, theme),
            pool_bar(:ets_pool, "ETS Tables", snap.ets_bytes, total_mem, :success, theme),
            pool_bar(:bin_pool, "Binaries", snap.bin_bytes, total_mem, :warning, theme)
          ]
        ),
        spacer(key: :beam_spacer),
        text(
          "GC cycles: #{state.gc_count} • Last reclaimed: #{state.last_gc_kb} KB",
          key: :gc_status_text,
          font_size: 12.0,
          align: :center,
          color: Theme.color(theme, :text_muted)
        ),
        Widgets.button("Run GC",
          key: :run_gc_btn,
          variant: :primary,
          height: 46.0,
          border_radius: 14.0,
          on_click: :run_gc,
          theme: theme
        )
      ]
    )
  end

  defp render_tab_body(%{active_tab: :gestures} = state, theme, accent_soft) do
    column(
      [
        key: :gestures_screen,
        flex_grow: 1.0,
        gap: 12.0
      ],
      [
        Widgets.card(
          [
            key: :counter_card,
            padding: 16.0,
            gap: 12.0,
            border_radius: 16.0,
            theme: theme
          ],
          [
            row([key: :counter_header, align: :center, justify: :space_between], [
              text("Native Touch Counter",
                key: :counter_title,
                font_size: 15.0,
                font_weight: :semibold,
                color: Theme.color(theme, :text)
              ),
              Widgets.badge("UIKit", key: :uikit_badge, variant: :primary, theme: theme)
            ]),
            box(
              [
                key: :counter_value_box,
                padding: {10.0, 0.0},
                align: :center,
                justify: :center,
                border_radius: 12.0,
                background_color: accent_soft
              ],
              [
                text("#{state.count}",
                  key: :counter_value,
                  font_size: 40.0,
                  font_weight: :bold,
                  align: :center,
                  color: Theme.color(theme, :primary)
                )
              ]
            ),
            row([key: :counter_buttons, gap: 10.0, height: 48.0], [
              Widgets.button("-1",
                key: :dec_btn,
                variant: :secondary,
                flex_grow: 1.0,
                height: 48.0,
                border_radius: 14.0,
                on_click: :dec_count,
                theme: theme
              ),
              Widgets.button("Reset",
                key: :reset_btn,
                variant: :ghost,
                width: 84.0,
                height: 48.0,
                border_radius: 14.0,
                on_click: :reset_count,
                theme: theme
              ),
              Widgets.button("+1",
                key: :inc_btn,
                variant: :primary,
                flex_grow: 1.0,
                height: 48.0,
                border_radius: 14.0,
                on_click: :inc_count,
                theme: theme
              )
            ])
          ]
        ),
        Widgets.card(
          [
            key: :accent_card,
            padding: 16.0,
            gap: 10.0,
            border_radius: 16.0,
            theme: theme
          ],
          [
            text("Accent Theme",
              key: :accent_title,
              font_size: 15.0,
              font_weight: :semibold,
              color: Theme.color(theme, :text)
            ),
            text("Tap a swatch to dynamically re-theme the iPhone UI",
              key: :accent_subtitle,
              font_size: 12.0,
              color: Theme.color(theme, :text_muted)
            ),
            row([key: :accent_swatches, gap: 8.0, height: 46.0], [
              for {id, label, color, _soft} <- @accents do
                selected? = state.accent == id

                box(
                  [
                    key: {:accent_btn, id},
                    flex_grow: 1.0,
                    height: 46.0,
                    align: :center,
                    justify: :center,
                    border_radius: 12.0,
                    background_color:
                      if(selected?, do: color, else: Theme.color(theme, :surface_alt)),
                    border_width: if(selected?, do: 2.0, else: 1.0),
                    border_color: if(selected?, do: Theme.color(theme, :text), else: color),
                    on_click: {:set_accent, id}
                  ],
                  [
                    text(label,
                      key: {:accent_label, id},
                      font_size: 12.0,
                      font_weight: :semibold,
                      align: :center,
                      color:
                        if(selected?,
                          do: {:rgba, 255, 255, 255, 255},
                          else: Theme.color(theme, :text)
                        )
                    )
                  ]
                )
              end
            ])
          ]
        ),
        Widgets.card(
          [
            key: :about_card,
            padding: 14.0,
            gap: 4.0,
            border_radius: 16.0,
            theme: theme
          ],
          [
            text("About Vitro iOS",
              key: :about_title,
              font_size: 14.0,
              font_weight: :semibold,
              color: Theme.color(theme, :text)
            ),
            text("Native UIKit primitives + CoreText layout driven by Elixir over TCP binary v1.",
              key: :about_body,
              font_size: 12.0,
              color: Theme.color(theme, :text_muted)
            )
          ]
        )
      ]
    )
  end

  defp render_task_rows([], theme, _accent_soft) do
    [
      Widgets.card([key: :tasks_empty, padding: 20.0, align: :center, theme: theme], [
        text("All clear! Add a task above.",
          key: :tasks_empty_text,
          font_size: 14.0,
          align: :center,
          color: Theme.color(theme, :text_muted)
        )
      ])
    ]
  end

  defp render_task_rows(tasks, theme, accent_soft) do
    Enum.map(tasks, fn task ->
      row_bg = if task.done, do: accent_soft, else: Theme.color(theme, :surface)

      row_border =
        if task.done, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)

      row(
        [
          key: {:task_row, task.id},
          height: 54.0,
          padding: {0.0, 12.0},
          gap: 12.0,
          align: :center,
          background_color: row_bg,
          border_color: row_border,
          border_width: 1.0,
          border_radius: 14.0,
          on_click: {:toggle_task, task.id}
        ],
        [
          box(
            [
              key: {:task_check, task.id},
              width: 24.0,
              height: 24.0,
              border_radius: 12.0,
              align: :center,
              justify: :center,
              background_color:
                if(task.done,
                  do: Theme.color(theme, :primary),
                  else: Theme.color(theme, :surface_alt)
                ),
              border_width: 1.5,
              border_color:
                if(task.done, do: Theme.color(theme, :primary), else: Theme.color(theme, :border))
            ],
            if(task.done,
              do: [
                text("✓",
                  key: {:task_check_mark, task.id},
                  font_size: 13.0,
                  font_weight: :bold,
                  align: :center,
                  color: Theme.color(theme, :primary_text)
                )
              ],
              else: []
            )
          ),
          text(task.title,
            key: {:task_title, task.id},
            flex_grow: 1.0,
            font_size: 15.0,
            font_weight: if(task.done, do: :regular, else: :medium),
            color:
              if(task.done, do: Theme.color(theme, :text_muted), else: Theme.color(theme, :text)),
            max_lines: 1
          ),
          box(
            [
              key: {:task_delete, task.id},
              width: 30.0,
              height: 30.0,
              border_radius: 15.0,
              align: :center,
              justify: :center,
              background_color: Theme.color(theme, :surface_alt),
              on_click: {:delete_task, task.id}
            ],
            [
              text("✕",
                key: {:task_delete_icon, task.id},
                font_size: 12.0,
                align: :center,
                color: Theme.color(theme, :text_muted)
              )
            ]
          )
        ]
      )
    end)
  end

  defp render_tab_bar(state, theme) do
    row(
      [
        key: :bottom_tab_bar,
        height: 52.0,
        padding: 4.0,
        gap: 6.0,
        align: :center,
        background_color: Theme.color(theme, :surface),
        border_color: Theme.color(theme, :border),
        border_width: 1.0,
        border_radius: 26.0
      ],
      Enum.map(@tabs, fn {id, label} ->
        active? = state.active_tab == id

        box(
          [
            key: {:tab_pill, id},
            flex_grow: 1.0,
            height: 44.0,
            border_radius: 22.0,
            align: :center,
            justify: :center,
            background_color:
              if(active?, do: Theme.color(theme, :primary), else: {:rgba, 0, 0, 0, 0}),
            on_click: {:select_tab, id}
          ],
          [
            text(label,
              key: {:tab_label, id},
              font_size: 14.0,
              font_weight: if(active?, do: :bold, else: :medium),
              align: :center,
              color:
                if(active?,
                  do: Theme.color(theme, :primary_text),
                  else: Theme.color(theme, :text_muted)
                )
            )
          ]
        )
      end)
    )
  end

  defp metric_card(key, label, value, subtitle, theme, accent_soft) do
    Widgets.card(
      [
        key: {:metric_card, key},
        flex_grow: 1.0,
        padding: 14.0,
        gap: 4.0,
        border_radius: 16.0,
        theme: theme
      ],
      [
        text(label,
          key: {:metric_label, key},
          font_size: 12.0,
          color: Theme.color(theme, :text_muted)
        ),
        text(value,
          key: {:metric_value, key},
          font_size: 22.0,
          font_weight: :bold,
          color: Theme.color(theme, :text)
        ),
        box(
          [
            key: {:metric_pill, key},
            padding: {2.0, 8.0},
            border_radius: 8.0,
            background_color: accent_soft
          ],
          [
            text(subtitle,
              key: {:metric_sub, key},
              font_size: 11.0,
              color: Theme.color(theme, :primary)
            )
          ]
        )
      ]
    )
  end

  defp pool_bar(key, label, bytes, total_bytes, variant, theme) do
    ratio = bytes / total_bytes
    mb = Float.round(bytes / 1_048_576, 1)

    column([key: key, gap: 4.0], [
      row([key: {key, :hdr}, align: :center, justify: :space_between], [
        text(label,
          key: {key, :lbl},
          font_size: 12.0,
          color: Theme.color(theme, :text)
        ),
        text("#{mb} MB (#{Float.round(ratio * 100.0, 1)}%)",
          key: {key, :val},
          font_size: 12.0,
          color: Theme.color(theme, :text_muted)
        )
      ]),
      Widgets.progress(ratio,
        key: {key, :bar},
        width: 342.0,
        height: 7.0,
        variant: variant,
        theme: theme
      )
    ])
  end

  ## Events & Lifecycle

  @impl true
  def handle_event({:select_tab, tab}, _event, state) do
    %{state | active_tab: tab}
  end

  def handle_event({:toggle_task, id}, _event, state) do
    tasks =
      Enum.map(state.tasks, fn task ->
        if task.id == id, do: %{task | done: not task.done}, else: task
      end)

    %{state | tasks: tasks}
  end

  def handle_event({:delete_task, id}, _event, state) do
    %{state | tasks: Enum.reject(state.tasks, &(&1.id == id))}
  end

  def handle_event(:draft_changed, %{data: %{text: text}}, state) do
    %{state | draft_task: text}
  end

  def handle_event(:add_task, _event, state) do
    title = String.trim(state.draft_task)

    if title == "" do
      state
    else
      id = state.next_task_id
      new_task = %{id: id, title: title, done: false}
      %{state | tasks: [new_task | state.tasks], next_task_id: id + 1, draft_task: ""}
    end
  end

  def handle_event(:run_gc, _event, state) do
    before_bytes = :erlang.memory(:total)

    Enum.each(Process.list(), fn pid ->
      if Process.alive?(pid), do: :erlang.garbage_collect(pid)
    end)

    after_bytes = :erlang.memory(:total)
    reclaimed_kb = Float.round(max(0, before_bytes - after_bytes) / 1024, 1)

    %{
      state
      | gc_count: state.gc_count + 1,
        last_gc_kb: reclaimed_kb,
        beam: sample_beam()
    }
  end

  def handle_event(:inc_count, _event, state) do
    %{state | count: state.count + 1}
  end

  def handle_event(:dec_count, _event, state) do
    %{state | count: state.count - 1}
  end

  def handle_event(:reset_count, _event, state) do
    %{state | count: 0}
  end

  def handle_event({:set_accent, accent}, _event, state) do
    %{state | accent: accent}
  end

  def handle_event(_tag, _event, state), do: state

  @impl true
  def handle_info(:tick, state) do
    if state.auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    %{state | beam: sample_beam()}
  end

  def handle_info(_msg, state), do: state

  ## Private Helpers

  defp build_theme(accent) do
    {_id, _label, primary, soft} =
      Enum.find(@accents, List.first(@accents), fn {id, _, _, _} -> id == accent end)

    theme =
      Theme.merge(Theme.dark(),
        colors: %{
          background: {:rgba, 11, 17, 32, 255},
          surface: {:rgba, 19, 28, 49, 255},
          surface_alt: {:rgba, 30, 41, 59, 255},
          border: {:rgba, 45, 59, 85, 255},
          text: {:rgba, 248, 250, 252, 255},
          text_muted: {:rgba, 148, 163, 184, 255},
          primary: primary,
          focus_ring: primary
        }
      )

    {theme, soft}
  end

  defp sample_beam do
    mem = :erlang.memory()
    {uptime_ms, _} = :erlang.statistics(:wall_clock)
    uptime_s = div(uptime_ms, 1_000)

    %{
      otp_release: to_string(:erlang.system_info(:otp_release)),
      ram_mb: Float.round(mem[:total] / 1_048_576, 1),
      total_bytes: mem[:total],
      proc_bytes: mem[:processes],
      ets_bytes: mem[:ets],
      bin_bytes: mem[:binary],
      processes: length(Process.list()),
      process_limit: :erlang.system_info(:process_limit),
      schedulers: :erlang.system_info(:schedulers_online),
      uptime_str: format_uptime(uptime_s)
    }
  end

  defp format_uptime(secs) when secs < 60, do: "#{secs}s"

  defp format_uptime(secs) when secs < 3_600 do
    m = div(secs, 60)
    s = rem(secs, 60)
    "#{m}m #{s}s"
  end

  defp format_uptime(secs) do
    h = div(secs, 3_600)
    m = div(rem(secs, 3_600), 60)
    "#{h}h #{m}m"
  end
end
