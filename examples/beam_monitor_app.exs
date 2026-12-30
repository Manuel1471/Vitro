defmodule BeamMonitorApp do
  @moduledoc """
  Showcase live BEAM telemetry monitor combining `Vitro.UI`, `Vitro.Theme`,
  `Vitro.Widgets`, `Vitro.VirtualList`, and live Erlang/OTP introspection.

  Run on macOS with:

      mix vitro.run examples/beam_monitor_app.exs --hot-reload
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Theme
  alias Vitro.VirtualList
  alias Vitro.Widgets

  @impl true
  def init(opts) do
    auto_refresh = Keyword.get(opts, :auto_refresh, true)

    if auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    snapshot = sample_beam()

    %{
      active_tab: :overview,
      theme_mode: :dark,
      scroll_y: 0.0,
      auto_refresh: auto_refresh,
      snapshot: snapshot
    }
  end

  @impl true
  def render(state) do
    theme = Theme.for_mode(state.theme_mode)
    snap = state.snapshot

    window(
      [
        key: :beam_monitor_window,
        title: "Vitro BEAM Monitor — OTP #{snap.otp_release}",
        width: 960,
        height: 640,
        direction: :column,
        background_color: Theme.color(theme, :background)
      ],
      [
        render_header(state, theme, snap),
        Widgets.divider(key: :header_divider, theme: theme),
        render_content(state, theme, snap)
      ]
    )
  end

  defp render_header(state, theme, snap) do
    row(
      [
        key: :header,
        padding: {Theme.space(theme, :sm), Theme.space(theme, :lg)},
        gap: Theme.space(theme, :md),
        align: :center,
        background_color: Theme.color(theme, :surface)
      ],
      [
        text("BEAM Live Monitor",
          key: :header_title,
          font_size: Theme.font_size(theme, :lg),
          font_weight: :bold,
          color: Theme.color(theme, :text)
        ),
        Widgets.badge("#{snap.process_count} procs",
          key: :proc_badge,
          variant: :success,
          theme: theme
        ),
        Widgets.badge("#{snap.schedulers} schedulers",
          key: :sched_badge,
          variant: :primary,
          theme: theme
        ),
        spacer(key: :header_spacer),
        Widgets.tabs(
          [{:overview, "Overview"}, {:processes, "Processes"}, {:memory, "Memory"}],
          state.active_tab,
          key: :monitor_tabs,
          on_select: :select_tab,
          theme: theme
        ),
        Widgets.switch(state.theme_mode == :dark,
          key: :theme_toggle,
          label: "Dark",
          on_change: :toggle_theme,
          theme: theme
        ),
        Widgets.button("Refresh",
          key: :refresh_btn,
          variant: :secondary,
          on_click: :refresh,
          theme: theme
        )
      ]
    )
  end

  defp render_content(%{active_tab: :processes} = state, theme, snap) do
    procs_tuple = List.to_tuple(snap.processes)

    column(
      [
        key: :processes_tab,
        flex_grow: 1.0,
        padding: Theme.space(theme, :lg),
        gap: Theme.space(theme, :sm)
      ],
      [
        row(
          [
            key: :proc_table_header,
            padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
            gap: Theme.space(theme, :md)
          ],
          [
            text("PID",
              key: :col_pid,
              width: 140.0,
              font_size: Theme.font_size(theme, :xs),
              font_weight: :bold,
              color: Theme.color(theme, :text_muted)
            ),
            text("Name / Initial Call",
              key: :col_name,
              flex_grow: 1.0,
              font_size: Theme.font_size(theme, :xs),
              font_weight: :bold,
              color: Theme.color(theme, :text_muted)
            ),
            text("Memory",
              key: :col_mem,
              width: 110.0,
              font_size: Theme.font_size(theme, :xs),
              font_weight: :bold,
              color: Theme.color(theme, :text_muted)
            ),
            text("MsgQ",
              key: :col_mq,
              width: 70.0,
              font_size: Theme.font_size(theme, :xs),
              font_weight: :bold,
              color: Theme.color(theme, :text_muted)
            )
          ]
        ),
        VirtualList.render(
          procs_tuple,
          [
            key: :proc_virtual_list,
            item_height: 36.0,
            scroll_y: state.scroll_y,
            viewport_height: 500.0,
            flex_grow: 1.0,
            overscan: 4,
            on_scroll: :list_scrolled
          ],
          fn proc, _idx ->
            row(
              [
                key: {:proc_row, proc.pid},
                height: 32.0,
                padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
                gap: Theme.space(theme, :md),
                align: :center,
                background_color: Theme.color(theme, :surface),
                border_radius: Theme.radius(theme, :sm)
              ],
              [
                text(proc.pid,
                  key: {:proc_pid, proc.pid},
                  width: 140.0,
                  font_size: Theme.font_size(theme, :xs),
                  color: Theme.color(theme, :text_muted)
                ),
                text(proc.label,
                  key: {:proc_label, proc.pid},
                  flex_grow: 1.0,
                  font_size: Theme.font_size(theme, :sm),
                  color: Theme.color(theme, :text),
                  max_lines: 1
                ),
                text(format_bytes(proc.memory),
                  key: {:proc_mem, proc.pid},
                  width: 110.0,
                  font_size: Theme.font_size(theme, :xs),
                  color: Theme.color(theme, :text)
                ),
                text("#{proc.msg_q}",
                  key: {:proc_mq, proc.pid},
                  width: 70.0,
                  font_size: Theme.font_size(theme, :xs),
                  color: Theme.color(theme, :text_muted)
                )
              ]
            )
          end
        )
      ]
    )
  end

  defp render_content(%{active_tab: :memory}, theme, snap) do
    mem = snap.memory
    total = max(1, mem[:total])

    buckets = [
      {:processes, "Processes", mem[:processes], :primary},
      {:ets, "ETS Tables", mem[:ets], :success},
      {:binary, "Refc Binaries", mem[:binary], :warning},
      {:code, "Loaded Code", mem[:code], :primary},
      {:atom, "Atom Table", mem[:atom], :danger}
    ]

    column(
      [
        key: :memory_tab,
        flex_grow: 1.0,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :md)
      ],
      [
        Widgets.card([key: :mem_breakdown_card, theme: theme], [
          text("BEAM Memory Breakdown (#{format_bytes(total)} total)",
            key: :mem_title,
            font_size: Theme.font_size(theme, :lg),
            font_weight: :bold,
            color: Theme.color(theme, :text)
          )
          | Enum.map(buckets, fn {id, label, bytes, variant} ->
              ratio = bytes / total

              column([key: {:mem_row, id}, gap: Theme.space(theme, :xs)], [
                row([key: {:mem_row_label, id}, align: :center], [
                  text(label,
                    key: {:mem_name, id},
                    font_size: Theme.font_size(theme, :sm),
                    color: Theme.color(theme, :text)
                  ),
                  spacer(key: {:mem_spacer, id}),
                  text("#{format_bytes(bytes)} (#{Float.round(ratio * 100.0, 1)}%)",
                    key: {:mem_val, id},
                    font_size: Theme.font_size(theme, :sm),
                    color: Theme.color(theme, :text_muted)
                  )
                ]),
                Widgets.progress(ratio,
                  key: {:mem_bar, id},
                  width: 840.0,
                  height: 10.0,
                  variant: variant,
                  theme: theme
                )
              ])
            end)
        ])
      ]
    )
  end

  defp render_content(_state, theme, snap) do
    mem = snap.memory
    proc_ratio = snap.process_count / max(1, snap.process_limit)
    atom_ratio = snap.atom_count / max(1, snap.atom_limit)

    column(
      [
        key: :overview_tab,
        flex_grow: 1.0,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :lg)
      ],
      [
        row([key: :kpi_row, gap: Theme.space(theme, :md)], [
          kpi_card(:kpi_total, "Total Memory", format_bytes(mem[:total]), theme),
          kpi_card(
            :kpi_procs,
            "Processes",
            "#{snap.process_count} / #{snap.process_limit}",
            theme
          ),
          kpi_card(:kpi_scheds, "Schedulers", "#{snap.schedulers} online", theme)
        ]),
        Widgets.card([key: :limits_card, theme: theme], [
          text("VM Capacity Utilization",
            key: :limits_title,
            font_size: Theme.font_size(theme, :md),
            font_weight: :semibold,
            color: Theme.color(theme, :text)
          ),
          text("Process Slots (#{snap.process_count} / #{snap.process_limit})",
            key: :proc_cap_label,
            font_size: Theme.font_size(theme, :sm),
            color: Theme.color(theme, :text_muted)
          ),
          Widgets.progress(proc_ratio,
            key: :proc_cap_bar,
            width: 840.0,
            variant: :success,
            theme: theme
          ),
          text("Atom Table (#{snap.atom_count} / #{snap.atom_limit})",
            key: :atom_cap_label,
            font_size: Theme.font_size(theme, :sm),
            color: Theme.color(theme, :text_muted)
          ),
          Widgets.progress(atom_ratio,
            key: :atom_cap_bar,
            width: 840.0,
            variant: :primary,
            theme: theme
          )
        ])
      ]
    )
  end

  defp kpi_card(key, label, value, theme) do
    Widgets.card([key: key, flex_grow: 1.0, theme: theme], [
      text(label,
        key: {key, :label},
        font_size: Theme.font_size(theme, :sm),
        color: Theme.color(theme, :text_muted)
      ),
      text(value,
        key: {key, :value},
        font_size: Theme.font_size(theme, :xl),
        font_weight: :bold,
        color: Theme.color(theme, :text)
      )
    ])
  end

  @impl true
  def handle_event({:select_tab, tab}, _event, state) do
    %{state | active_tab: tab, scroll_y: 0.0}
  end

  def handle_event(:toggle_theme, _event, state) do
    next_mode = if state.theme_mode == :light, do: :dark, else: :light
    %{state | theme_mode: next_mode}
  end

  def handle_event(:refresh, _event, state) do
    %{state | snapshot: sample_beam()}
  end

  def handle_event(:list_scrolled, %{data: %{scroll_y: sy}}, state) do
    %{state | scroll_y: sy}
  end

  def handle_event(_tag, _event, state), do: state

  @impl true
  def handle_info(:tick, state) do
    if state.auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    %{state | snapshot: sample_beam()}
  end

  def handle_info(_msg, state), do: state

  # --- BEAM Introspection Helpers ---

  defp sample_beam do
    memory = :erlang.memory()
    pids = Process.list()

    processes =
      pids
      |> Enum.map(&inspect_process/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort_by(& &1.memory, :desc)

    %{
      otp_release: to_string(:erlang.system_info(:otp_release)),
      schedulers: :erlang.system_info(:schedulers_online),
      process_count: length(pids),
      process_limit: :erlang.system_info(:process_limit),
      atom_count: :erlang.system_info(:atom_count),
      atom_limit: :erlang.system_info(:atom_limit),
      memory: Map.new(memory),
      processes: processes
    }
  end

  defp inspect_process(pid) do
    case Process.info(pid, [:registered_name, :initial_call, :memory, :message_queue_len]) do
      nil ->
        nil

      info ->
        label =
          case Keyword.get(info, :registered_name) do
            name when is_atom(name) and name != [] ->
              inspect(name)

            _ ->
              {m, f, a} = Keyword.get(info, :initial_call, {:unknown, :init, 0})
              "#{inspect(m)}.#{f}/#{a}"
          end

        %{
          pid: inspect(pid),
          label: label,
          memory: Keyword.get(info, :memory, 0),
          msg_q: Keyword.get(info, :message_queue_len, 0)
        }
    end
  end

  defp format_bytes(bytes) when bytes >= 1_048_576 do
    "#{Float.round(bytes / 1_048_576, 2)} MB"
  end

  defp format_bytes(bytes) when bytes >= 1_024 do
    "#{Float.round(bytes / 1_024, 1)} KB"
  end

  defp format_bytes(bytes), do: "#{bytes} B"
end
