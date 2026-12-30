defmodule VitroStudioApp do
  @moduledoc """
  Vitro Studio — a native dark-mode macOS developer utility in 100% pure Elixir.

  Features three integrated workspaces:
  1. **Tasks** — Interactive task manager persisted to `~/.vitro_studio.dets` via `Vitro.Store`.
  2. **Notes** — Searchable developer scratchpad persisted to disk via `Vitro.Store`.
  3. **BEAM Live** — Real-time Erlang/Elixir VM telemetry with 1s live ticks and on-demand GC.

  Run on macOS with:

      mix vitro.run examples/vitro_studio.exs --width 960 --height 640 --hot-reload
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Store
  alias Vitro.VirtualList

  # --- Sleek Dark Mode Palette ---
  @sidebar_bg {:rgba, 15, 23, 42, 255}
  @canvas_bg {:rgba, 11, 17, 32, 255}
  @surface {:rgba, 30, 41, 59, 255}
  @surface_alt {:rgba, 15, 23, 42, 255}
  @border {:rgba, 51, 65, 85, 255}

  @sky {:rgba, 56, 189, 248, 255}
  @indigo {:rgba, 99, 102, 241, 255}
  @success {:rgba, 34, 197, 94, 255}
  @warning {:rgba, 245, 158, 11, 255}
  @danger {:rgba, 239, 68, 68, 255}

  @text {:rgba, 248, 250, 252, 255}
  @text_muted {:rgba, 148, 163, 184, 255}
  @dark_ink {:rgba, 11, 17, 32, 255}
  @transparent {:rgba, 0, 0, 0, 0}

  @tasks_key :tasks
  @notes_key :notes

  @impl true
  def init(opts) do
    store_path =
      Keyword.get_lazy(opts, :store_path, fn ->
        Path.join(System.user_home!(), ".vitro_studio.dets")
      end)

    auto_refresh = Keyword.get(opts, :auto_refresh, true)
    store = start_store(store_path)

    {tasks, next_task_id} = load_or_seed_tasks(store)
    {notes, next_note_id} = load_or_seed_notes(store)

    selected_note_id =
      case notes do
        [first | _] -> first.id
        [] -> nil
      end

    if auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    %{
      store: store,
      store_path: store_path,
      active_tab: :tasks,
      auto_refresh: auto_refresh,
      # Tasks state
      tasks: tasks,
      next_task_id: next_task_id,
      task_draft: "",
      task_filter: :all,
      task_scroll_y: 0.0,
      # Notes state
      notes: notes,
      next_note_id: next_note_id,
      selected_note_id: selected_note_id,
      note_search: "",
      note_scroll_y: 0.0,
      # BEAM Live state
      beam: sample_beam(1),
      gc_count: 0,
      last_gc_reclaimed: nil
    }
  end

  @impl true
  def render(state) do
    window(
      [
        key: :studio_window,
        title: "Vitro Studio",
        width: 960.0,
        height: 640.0,
        min_width: 820.0,
        min_height: 540.0,
        direction: :row,
        align: :stretch,
        background_color: @sidebar_bg
      ],
      [
        render_sidebar(state),
        box(
          key: :sidebar_divider,
          width: 1.0,
          flex_shrink: 0.0,
          background_color: @border
        ),
        render_workspace(state)
      ]
    )
  end

  # --- Sidebar ---

  defp render_sidebar(state) do
    active_tasks = Enum.count(state.tasks, &(not &1.done))
    notes_count = length(state.notes)

    column(
      [
        key: :sidebar,
        width: 210.0,
        flex_shrink: 0.0,
        padding: 18.0,
        gap: 14.0,
        background_color: @sidebar_bg
      ],
      [
        render_brand_header(),
        box(
          key: :brand_divider,
          width: {:percent, 100.0},
          height: 1.0,
          flex_shrink: 0.0,
          background_color: @border
        ),
        text("WORKSPACE",
          key: :nav_section_label,
          font_size: 10,
          font_weight: :semibold,
          color: @text_muted
        ),
        column([key: :nav_list, gap: 6.0, width: {:percent, 100.0}], [
          nav_item(
            :tasks,
            "Tasks",
            "#{active_tasks}",
            @sky,
            state.active_tab == :tasks
          ),
          nav_item(
            :notes,
            "Notes",
            "#{notes_count}",
            @indigo,
            state.active_tab == :notes
          ),
          nav_item(
            :beam,
            "BEAM Live",
            "LIVE",
            @success,
            state.active_tab == :beam
          )
        ]),
        spacer(key: :sidebar_spacer),
        render_sidebar_footer(state)
      ]
    )
  end

  defp render_brand_header do
    row(
      [
        key: :brand_header,
        width: {:percent, 100.0},
        align: :center,
        gap: 10.0,
        padding: {2.0, 0.0, 4.0, 0.0}
      ],
      [
        box(
          [
            key: :brand_mark,
            width: 32.0,
            height: 32.0,
            border_radius: 9.0,
            background_color: @indigo,
            align: :center,
            justify: :center,
            flex_shrink: 0.0
          ],
          [
            text("V",
              key: :brand_letter,
              font_size: 16,
              font_weight: :bold,
              color: @text,
              align: :center
            )
          ]
        ),
        column([key: :brand_titles, gap: 2.0, flex_grow: 1.0], [
          text("Vitro Studio",
            key: :brand_name,
            font_size: 15,
            font_weight: :bold,
            color: @text,
            max_lines: 1
          ),
          text("Pure Elixir Native",
            key: :brand_sub,
            font_size: 11,
            color: @sky,
            max_lines: 1
          )
        ])
      ]
    )
  end

  defp nav_item(tab_id, label, badge_text, badge_color, active?) do
    bg = if active?, do: {:rgba, 56, 189, 248, 28}, else: @transparent
    border = if active?, do: {:rgba, 56, 189, 248, 120}, else: @transparent
    border_w = if active?, do: 1.0, else: 0.0
    label_color = if active?, do: @text, else: @text_muted
    indicator_color = if active?, do: @sky, else: @transparent

    row(
      [
        key: {:nav_btn, tab_id},
        width: {:percent, 100.0},
        height: 38.0,
        padding: {0.0, 10.0},
        gap: 10.0,
        align: :center,
        background_color: bg,
        border_color: border,
        border_width: border_w,
        border_radius: 10.0,
        on_click: {:select_tab, tab_id}
      ],
      [
        box(
          key: {:nav_indicator, tab_id},
          width: 3.0,
          height: 16.0,
          border_radius: 2.0,
          background_color: indicator_color,
          flex_shrink: 0.0
        ),
        text(label,
          key: {:nav_label, tab_id},
          flex_grow: 1.0,
          font_size: 13,
          font_weight: if(active?, do: :semibold, else: :regular),
          color: label_color,
          max_lines: 1
        ),
        badge_pill(
          {:nav_badge, tab_id},
          badge_text,
          if(active?, do: badge_color, else: @text_muted),
          if(active?, do: {:rgba, 30, 41, 59, 255}, else: {:rgba, 30, 41, 59, 180})
        )
      ]
    )
  end

  defp render_sidebar_footer(state) do
    snap = state.beam

    column(
      [
        key: :sidebar_footer,
        width: {:percent, 100.0},
        padding: 12.0,
        gap: 6.0,
        background_color: @surface,
        border_color: @border,
        border_width: 1.0,
        border_radius: 10.0
      ],
      [
        row([key: :footer_status_row, gap: 6.0, align: :center], [
          box(
            key: :footer_dot,
            width: 8.0,
            height: 8.0,
            border_radius: 4.0,
            background_color: @success,
            flex_shrink: 0.0
          ),
          text("OTP #{snap.otp_release} · BEAM",
            key: :footer_otp,
            font_size: 11,
            font_weight: :semibold,
            color: @text,
            max_lines: 1
          )
        ]),
        text("#{snap.process_count} procs · #{format_mb(snap.memory_total)} MB",
          key: :footer_stats,
          font_size: 10,
          color: @text_muted,
          max_lines: 1
        ),
        text(Path.basename(state.store_path),
          key: :footer_store,
          font_size: 10,
          color: @sky,
          max_lines: 1
        )
      ]
    )
  end

  # --- Main Workspace Router ---

  defp render_workspace(state) do
    content =
      case state.active_tab do
        :tasks -> render_tasks_tab(state)
        :notes -> render_notes_tab(state)
        :beam -> render_beam_tab(state)
      end

    column(
      [
        key: :main_workspace,
        flex_grow: 1.0,
        padding: 24.0,
        gap: 18.0,
        background_color: @canvas_bg
      ],
      content
    )
  end

  # --- Tab 1: Tasks ---

  defp render_tasks_tab(state) do
    total_count = length(state.tasks)
    done_count = Enum.count(state.tasks, & &1.done)
    active_count = total_count - done_count
    pct_float = if total_count > 0, do: done_count * 100.0 / total_count, else: 0.0
    pct_int = round(pct_float)

    filtered_tasks = filter_tasks(state.tasks, state.task_filter)

    [
      row(
        [
          key: :tasks_header,
          width: {:percent, 100.0},
          height: 44.0,
          align: :center,
          justify: :space_between
        ],
        [
          column([key: :tasks_title_col, gap: 2.0], [
            text("Tasks",
              key: :tasks_heading,
              font_size: 22,
              font_weight: :bold,
              color: @text
            ),
            text("#{active_count} active · #{done_count} completed · persisted on disk",
              key: :tasks_subtitle,
              font_size: 12,
              color: @text_muted
            )
          ]),
          row(
            [
              key: :task_filter_group,
              padding: 4.0,
              gap: 4.0,
              align: :center,
              background_color: @surface,
              border_color: @border,
              border_width: 1.0,
              border_radius: 10.0
            ],
            [
              filter_pill(:all, "All", state.task_filter == :all),
              filter_pill(:active, "Active", state.task_filter == :active),
              filter_pill(:done, "Done", state.task_filter == :done)
            ]
          )
        ]
      ),
      column(
        [
          key: :task_progress_card,
          width: {:percent, 100.0},
          padding: 14.0,
          gap: 10.0,
          background_color: @surface,
          border_color: @border,
          border_width: 1.0,
          border_radius: 10.0
        ],
        [
          row(
            [
              key: :task_progress_header,
              width: {:percent, 100.0},
              align: :center,
              justify: :space_between
            ],
            [
              text("Completion Progress",
                key: :task_progress_label,
                font_size: 13,
                font_weight: :semibold,
                color: @text
              ),
              text("#{done_count} / #{total_count} (#{pct_int}%)",
                key: :task_progress_pct,
                font_size: 13,
                font_weight: :bold,
                color: if(pct_int == 100 and total_count > 0, do: @success, else: @sky)
              )
            ]
          ),
          progress_bar(
            :task_progress_bar,
            pct_float,
            8.0,
            if(pct_int == 100 and total_count > 0, do: @success, else: @sky)
          )
        ]
      ),
      row(
        [
          key: :task_composer,
          width: {:percent, 100.0},
          height: 40.0,
          gap: 10.0,
          align: :center
        ],
        [
          text_input(
            key: :task_input,
            value: state.task_draft,
            placeholder: "Add a new task...",
            flex_grow: 1.0,
            height: 40.0,
            padding: 10.0,
            font_size: 14,
            color: @text,
            placeholder_color: @text_muted,
            background_color: @surface,
            border_color: @border,
            border_width: 1.0,
            border_radius: 10.0,
            on_change: :task_draft_changed,
            on_key_down: :task_input_key_down
          ),
          row(
            [
              key: :add_task_btn,
              width: 112.0,
              height: 40.0,
              border_radius: 10.0,
              background_color: @sky,
              align: :center,
              justify: :center,
              flex_shrink: 0.0,
              on_click: :add_task
            ],
            [
              text("Add Task",
                key: :add_task_label,
                font_size: 13,
                font_weight: :semibold,
                color: @dark_ink,
                align: :center
              )
            ]
          )
        ]
      ),
      render_task_list(state, filtered_tasks)
    ]
  end

  defp render_task_list(_state, []) do
    column(
      [
        key: :tasks_empty_card,
        flex_grow: 1.0,
        width: {:percent, 100.0},
        align: :center,
        justify: :center,
        gap: 6.0,
        background_color: @surface,
        border_color: @border,
        border_width: 1.0,
        border_radius: 10.0
      ],
      [
        text("No tasks match this filter",
          key: :tasks_empty_title,
          font_size: 15,
          font_weight: :semibold,
          color: @text
        ),
        text("Type a task above and click Add Task to save it to Vitro.Store.",
          key: :tasks_empty_hint,
          font_size: 12,
          color: @text_muted
        )
      ]
    )
  end

  defp render_task_list(state, filtered_tasks) do
    tasks_tuple = List.to_tuple(filtered_tasks)

    VirtualList.render(
      tasks_tuple,
      [
        key: :tasks_virtual_list,
        item_height: 54.0,
        scroll_y: state.task_scroll_y,
        viewport_height: 400.0,
        flex_grow: 1.0,
        width: {:percent, 100.0},
        overscan: 4,
        on_scroll: :task_list_scrolled
      ],
      fn task, _idx ->
        row(
          [
            key: {:task_row, task.id},
            height: 46.0,
            margin: {0.0, 0.0, 8.0, 0.0},
            padding: {0.0, 14.0},
            gap: 12.0,
            align: :center,
            background_color: @surface,
            border_color: if(task.done, do: {:rgba, 34, 197, 94, 90}, else: @border),
            border_width: 1.0,
            border_radius: 10.0
          ],
          [
            box(
              [
                key: {:task_checkbox, task.id},
                width: 22.0,
                height: 22.0,
                border_radius: 6.0,
                border_width: 1.5,
                border_color: if(task.done, do: @success, else: @sky),
                background_color: if(task.done, do: @success, else: @surface_alt),
                align: :center,
                justify: :center,
                flex_shrink: 0.0,
                on_click: {:toggle_task, task.id}
              ],
              if(task.done,
                do: [
                  text("✓",
                    key: {:task_check_mark, task.id},
                    font_size: 13,
                    font_weight: :bold,
                    color: @dark_ink,
                    align: :center
                  )
                ],
                else: []
              )
            ),
            text(task.title,
              key: {:task_title, task.id},
              flex_grow: 1.0,
              font_size: 14,
              font_weight: if(task.done, do: :regular, else: :medium),
              color: if(task.done, do: @text_muted, else: @text),
              max_lines: 1,
              on_click: {:toggle_task, task.id}
            ),
            badge_pill(
              {:task_status, task.id},
              if(task.done, do: "DONE", else: "OPEN"),
              if(task.done, do: @success, else: @sky),
              if(task.done, do: {:rgba, 34, 197, 94, 28}, else: {:rgba, 56, 189, 248, 28})
            ),
            row(
              [
                key: {:delete_task_btn, task.id},
                width: 64.0,
                height: 28.0,
                border_radius: 7.0,
                background_color: {:rgba, 239, 68, 68, 26},
                border_color: {:rgba, 239, 68, 68, 95},
                border_width: 1.0,
                align: :center,
                justify: :center,
                flex_shrink: 0.0,
                on_click: {:delete_task, task.id}
              ],
              [
                text("Delete",
                  key: {:delete_task_label, task.id},
                  font_size: 11,
                  font_weight: :semibold,
                  color: @danger,
                  align: :center
                )
              ]
            )
          ]
        )
      end
    )
  end

  defp filter_pill(filter_id, label, active?) do
    row(
      [
        key: {:task_filter, filter_id},
        height: 28.0,
        padding: {0.0, 12.0},
        border_radius: 7.0,
        background_color: if(active?, do: @indigo, else: @transparent),
        align: :center,
        justify: :center,
        on_click: {:set_task_filter, filter_id}
      ],
      [
        text(label,
          key: {:task_filter_label, filter_id},
          font_size: 12,
          font_weight: if(active?, do: :semibold, else: :regular),
          color: if(active?, do: @text, else: @text_muted),
          align: :center,
          max_lines: 1
        )
      ]
    )
  end

  # --- Tab 2: Notes ---

  defp render_notes_tab(state) do
    filtered_notes = filter_notes(state.notes, state.note_search)
    selected = Enum.find(state.notes, &(&1.id == state.selected_note_id))

    [
      row(
        [
          key: :notes_header,
          width: {:percent, 100.0},
          height: 44.0,
          align: :center,
          justify: :space_between
        ],
        [
          column([key: :notes_title_col, gap: 2.0], [
            text("Notes",
              key: :notes_heading,
              font_size: 22,
              font_weight: :bold,
              color: @text
            ),
            text(
              "#{length(state.notes)} notes · #{length(filtered_notes)} visible · saved on disk",
              key: :notes_subtitle,
              font_size: 12,
              color: @text_muted
            )
          ]),
          row(
            [
              key: :new_note_btn,
              width: 118.0,
              height: 36.0,
              border_radius: 10.0,
              background_color: @indigo,
              align: :center,
              justify: :center,
              flex_shrink: 0.0,
              on_click: :new_note
            ],
            [
              text("+ New Note",
                key: :new_note_label,
                font_size: 13,
                font_weight: :semibold,
                color: @text,
                align: :center
              )
            ]
          )
        ]
      ),
      row(
        [
          key: :notes_split,
          flex_grow: 1.0,
          width: {:percent, 100.0},
          gap: 16.0,
          align: :stretch
        ],
        [
          render_notes_list_pane(state, filtered_notes),
          render_note_editor_pane(selected)
        ]
      )
    ]
  end

  defp render_notes_list_pane(state, filtered_notes) do
    notes_tuple = List.to_tuple(filtered_notes)

    column(
      [
        key: :notes_list_pane,
        width: 240.0,
        flex_shrink: 0.0,
        gap: 10.0
      ],
      [
        text_input(
          key: :note_search_input,
          value: state.note_search,
          placeholder: "Search notes...",
          width: 240.0,
          height: 36.0,
          padding: 8.0,
          font_size: 13,
          color: @text,
          placeholder_color: @text_muted,
          background_color: @surface,
          border_color: @border,
          border_width: 1.0,
          border_radius: 10.0,
          on_change: :note_search_changed
        ),
        if(filtered_notes == [],
          do:
            column(
              [
                key: :notes_empty_list,
                flex_grow: 1.0,
                width: 240.0,
                align: :center,
                justify: :center,
                padding: 16.0,
                background_color: @surface,
                border_color: @border,
                border_width: 1.0,
                border_radius: 10.0
              ],
              [
                text("No matching notes",
                  key: :notes_empty_list_text,
                  font_size: 13,
                  color: @text_muted,
                  align: :center
                )
              ]
            ),
          else:
            VirtualList.render(
              notes_tuple,
              [
                key: :notes_virtual_list,
                item_height: 68.0,
                scroll_y: state.note_scroll_y,
                viewport_height: 480.0,
                flex_grow: 1.0,
                width: 240.0,
                overscan: 4,
                on_scroll: :note_list_scrolled
              ],
              fn note, _idx ->
                selected? = note.id == state.selected_note_id
                bg = if selected?, do: {:rgba, 99, 102, 241, 42}, else: @surface
                border_c = if selected?, do: @indigo, else: @border

                preview =
                  case String.trim(note.body) do
                    "" -> "Empty note..."
                    text_body -> text_body
                  end

                column(
                  [
                    key: {:note_list_item, note.id},
                    height: 60.0,
                    margin: {0.0, 0.0, 8.0, 0.0},
                    padding: {10.0, 12.0},
                    gap: 4.0,
                    background_color: bg,
                    border_color: border_c,
                    border_width: 1.0,
                    border_radius: 10.0,
                    on_click: {:select_note, note.id}
                  ],
                  [
                    text(if(note.title == "", do: "Untitled Note", else: note.title),
                      key: {:note_item_title, note.id},
                      font_size: 13,
                      font_weight: :semibold,
                      color: @text,
                      max_lines: 1
                    ),
                    text(preview,
                      key: {:note_item_preview, note.id},
                      font_size: 11,
                      color: @text_muted,
                      max_lines: 1
                    )
                  ]
                )
              end
            )
        )
      ]
    )
  end

  defp render_note_editor_pane(nil) do
    column(
      [
        key: :note_editor_empty,
        flex_grow: 1.0,
        align: :center,
        justify: :center,
        gap: 8.0,
        padding: 24.0,
        background_color: @surface,
        border_color: @border,
        border_width: 1.0,
        border_radius: 10.0
      ],
      [
        text("Select a note or create a new one",
          key: :note_editor_empty_title,
          font_size: 15,
          font_weight: :semibold,
          color: @text
        ),
        text("All notes are persisted automatically to Vitro.Store.",
          key: :note_editor_empty_sub,
          font_size: 12,
          color: @text_muted
        )
      ]
    )
  end

  defp render_note_editor_pane(note) do
    word_count = note.body |> String.split(~r/\s+/, trim: true) |> length()
    char_count = String.length(note.body)

    column(
      [
        key: :note_editor_card,
        flex_grow: 1.0,
        padding: 18.0,
        gap: 12.0,
        background_color: @surface,
        border_color: @border,
        border_width: 1.0,
        border_radius: 10.0
      ],
      [
        row(
          [
            key: :note_editor_meta,
            width: {:percent, 100.0},
            height: 30.0,
            align: :center,
            justify: :space_between
          ],
          [
            row([key: :note_counters, gap: 8.0, align: :center], [
              badge_pill(
                :note_word_count,
                "#{word_count} words",
                @sky,
                {:rgba, 56, 189, 248, 28}
              ),
              badge_pill(
                :note_char_count,
                "#{char_count} chars",
                @text,
                {:rgba, 99, 102, 241, 40}
              )
            ]),
            row(
              [
                key: :delete_note_btn,
                width: 96.0,
                height: 30.0,
                border_radius: 8.0,
                background_color: {:rgba, 239, 68, 68, 26},
                border_color: {:rgba, 239, 68, 68, 95},
                border_width: 1.0,
                align: :center,
                justify: :center,
                on_click: {:delete_note, note.id}
              ],
              [
                text("Delete Note",
                  key: :delete_note_label,
                  font_size: 11,
                  font_weight: :semibold,
                  color: @danger,
                  align: :center
                )
              ]
            )
          ]
        ),
        text("TITLE",
          key: :note_title_label,
          font_size: 10,
          font_weight: :semibold,
          color: @text_muted
        ),
        text_input(
          key: {:note_title_input, note.id},
          value: note.title,
          placeholder: "Note title...",
          width: {:percent, 100.0},
          height: 38.0,
          padding: 10.0,
          font_size: 15,
          color: @text,
          placeholder_color: @text_muted,
          background_color: @surface_alt,
          border_color: @border,
          border_width: 1.0,
          border_radius: 8.0,
          on_change: :note_title_changed
        ),
        text("BODY",
          key: :note_body_label,
          font_size: 10,
          font_weight: :semibold,
          color: @text_muted
        ),
        text_input(
          key: {:note_body_input, note.id},
          value: note.body,
          placeholder: "Write your developer scratchpad note...",
          multiline: true,
          width: {:percent, 100.0},
          height: 46.0,
          padding: 10.0,
          font_size: 13,
          color: @text,
          placeholder_color: @text_muted,
          background_color: @surface_alt,
          border_color: @border,
          border_width: 1.0,
          border_radius: 8.0,
          on_change: :note_body_changed
        ),
        column(
          [
            key: :note_preview_card,
            flex_grow: 1.0,
            width: {:percent, 100.0},
            padding: 14.0,
            gap: 8.0,
            background_color: @canvas_bg,
            border_color: @border,
            border_width: 1.0,
            border_radius: 8.0
          ],
          [
            text("PREVIEW",
              key: :note_preview_tag,
              font_size: 10,
              font_weight: :semibold,
              color: @sky
            ),
            text(if(note.title == "", do: "Untitled Note", else: note.title),
              key: :note_preview_title,
              font_size: 15,
              font_weight: :bold,
              color: @text,
              max_lines: 1
            ),
            text(if(note.body == "", do: "Nothing written yet.", else: note.body),
              key: :note_preview_body,
              font_size: 13,
              line_height: 1.4,
              color: @text_muted
            )
          ]
        )
      ]
    )
  end

  # --- Tab 3: BEAM Live ---

  defp render_beam_tab(state) do
    snap = state.beam
    total_mem = max(1, snap.memory_total)

    gc_feedback =
      if state.last_gc_reclaimed != nil do
        "Last GC reclaimed #{format_kb(state.last_gc_reclaimed)} · #{state.gc_count} runs"
      else
        "Total allocated: #{format_mb(total_mem)} MB"
      end

    buckets = [
      {:processes, "Processes", snap.memory_processes, @sky},
      {:binary, "Binary", snap.memory_binary, @indigo},
      {:ets, "ETS", snap.memory_ets, @success},
      {:code, "Code", snap.memory_code, @warning},
      {:system, "System", snap.memory_system, @danger}
    ]

    [
      row(
        [
          key: :beam_header,
          width: {:percent, 100.0},
          height: 44.0,
          align: :center,
          justify: :space_between
        ],
        [
          column([key: :beam_title_col, gap: 2.0], [
            text("BEAM Live",
              key: :beam_heading,
              font_size: 22,
              font_weight: :bold,
              color: @text
            ),
            text("Erlang/OTP #{snap.otp_release} live telemetry · 1s interval",
              key: :beam_subtitle,
              font_size: 12,
              color: @text_muted
            )
          ]),
          row(
            [
              key: :run_gc_btn,
              width: 170.0,
              height: 38.0,
              border_radius: 10.0,
              background_color: @sky,
              align: :center,
              justify: :center,
              flex_shrink: 0.0,
              on_click: :run_gc
            ],
            [
              text("Run Garbage Collect",
                key: :run_gc_label,
                font_size: 13,
                font_weight: :semibold,
                color: @dark_ink,
                align: :center
              )
            ]
          )
        ]
      ),
      row(
        [
          key: :beam_kpi_row,
          width: {:percent, 100.0},
          height: 92.0,
          gap: 12.0,
          align: :stretch
        ],
        [
          kpi_card(:kpi_ram, "Total RAM", "#{format_mb(total_mem)} MB", "BEAM footprint", @sky),
          kpi_card(
            :kpi_procs,
            "Processes",
            "#{snap.process_count}",
            "of #{snap.process_limit} limit",
            @success
          ),
          kpi_card(
            :kpi_scheds,
            "Schedulers",
            "#{snap.schedulers}",
            "online cores",
            @indigo
          ),
          kpi_card(
            :kpi_uptime,
            "Uptime",
            format_uptime(snap.uptime_seconds),
            "HH:MM:SS",
            @warning
          )
        ]
      ),
      column(
        [
          key: :beam_breakdown_card,
          flex_grow: 1.0,
          width: {:percent, 100.0},
          padding: 20.0,
          gap: 14.0,
          background_color: @surface,
          border_color: @border,
          border_width: 1.0,
          border_radius: 10.0
        ],
        [
          row(
            [
              key: :beam_breakdown_header,
              width: {:percent, 100.0},
              align: :center,
              justify: :space_between
            ],
            [
              text("Memory Breakdown",
                key: :beam_breakdown_title,
                font_size: 16,
                font_weight: :bold,
                color: @text
              ),
              text(gc_feedback,
                key: :beam_gc_feedback,
                font_size: 12,
                font_weight: :medium,
                color: if(state.last_gc_reclaimed != nil, do: @success, else: @text_muted)
              )
            ]
          )
          | Enum.map(buckets, fn {id, label, bytes, color} ->
              pct = clamp(bytes * 100.0 / total_mem, 0.0, 100.0)
              pct_str = :erlang.float_to_binary(pct, decimals: 1)

              column([key: {:mem_bucket, id}, width: {:percent, 100.0}, gap: 6.0], [
                row(
                  [
                    key: {:mem_bucket_header, id},
                    width: {:percent, 100.0},
                    align: :center,
                    justify: :space_between
                  ],
                  [
                    text(label,
                      key: {:mem_bucket_name, id},
                      font_size: 13,
                      font_weight: :medium,
                      color: @text
                    ),
                    text("#{format_mb(bytes)} MB (#{pct_str}%)",
                      key: {:mem_bucket_val, id},
                      font_size: 12,
                      color: @text_muted
                    )
                  ]
                ),
                progress_bar({:mem_bucket_bar, id}, pct, 10.0, color)
              ])
            end)
        ]
      ),
      row(
        [
          key: :beam_footer_strip,
          width: {:percent, 100.0},
          height: 42.0,
          padding: {0.0, 16.0},
          align: :center,
          justify: :space_between,
          background_color: @surface,
          border_color: @border,
          border_width: 1.0,
          border_radius: 10.0
        ],
        [
          text("Atoms: #{snap.atom_count} / #{snap.atom_limit}",
            key: :beam_atoms_stat,
            font_size: 12,
            color: @text_muted
          ),
          text("ETS Tables: #{snap.ets_count}",
            key: :beam_ets_stat,
            font_size: 12,
            color: @text_muted
          ),
          text("Sample ##{snap.sample_seq}",
            key: :beam_sample_seq,
            font_size: 12,
            font_weight: :semibold,
            color: @sky
          )
        ]
      )
    ]
  end

  defp kpi_card(key, label, value, sublabel, accent) do
    column(
      [
        key: key,
        flex_grow: 1.0,
        padding: 14.0,
        gap: 4.0,
        background_color: @surface,
        border_color: @border,
        border_width: 1.0,
        border_radius: 10.0
      ],
      [
        text(label,
          key: {key, :label},
          font_size: 11,
          font_weight: :semibold,
          color: @text_muted,
          max_lines: 1
        ),
        text(value,
          key: {key, :value},
          font_size: 20,
          font_weight: :bold,
          color: accent,
          max_lines: 1
        ),
        text(sublabel,
          key: {key, :sublabel},
          font_size: 11,
          color: @text_muted,
          max_lines: 1
        )
      ]
    )
  end

  # --- Shared UI Helpers ---

  defp progress_bar(key, pct_float, height, fill_color) do
    clamped = clamp(pct_float, 0.0, 100.0)
    radius = height / 2.0

    fill_children =
      if clamped > 0.0 do
        [
          box(
            key: {key, :fill},
            width: {:percent, clamped},
            height: height,
            border_radius: radius,
            background_color: fill_color
          )
        ]
      else
        []
      end

    row(
      [
        key: key,
        width: {:percent, 100.0},
        height: height,
        border_radius: radius,
        background_color: @surface_alt,
        clip: true
      ],
      fill_children
    )
  end

  defp badge_pill(key, label, fg_color, bg_color) do
    row(
      [
        key: key,
        height: 22.0,
        padding: {0.0, 8.0},
        border_radius: 11.0,
        background_color: bg_color,
        align: :center,
        justify: :center,
        flex_shrink: 0.0
      ],
      [
        text(label,
          key: {key, :text},
          font_size: 10,
          font_weight: :semibold,
          color: fg_color,
          align: :center
        )
      ]
    )
  end

  # --- Event Handling ---

  @impl true
  def handle_event({:select_tab, tab}, _event, state) when tab in [:tasks, :notes, :beam] do
    %{state | active_tab: tab}
  end

  def handle_event(:task_draft_changed, %{data: %{text: text}}, state) when is_binary(text) do
    %{state | task_draft: text}
  end

  def handle_event(:task_input_key_down, %{data: %{key_code: code}}, state)
      when code in [13, 36, 76] do
    add_task_from_draft(state)
  end

  def handle_event(:add_task, _event, state) do
    add_task_from_draft(state)
  end

  def handle_event({:set_task_filter, filter}, _event, state)
      when filter in [:all, :active, :done] do
    %{state | task_filter: filter, task_scroll_y: 0.0}
  end

  def handle_event({:toggle_task, id}, _event, state) do
    tasks =
      Enum.map(state.tasks, fn task ->
        if task.id == id, do: %{task | done: not task.done}, else: task
      end)

    persist_tasks(state.store, tasks)
    %{state | tasks: tasks}
  end

  def handle_event({:delete_task, id}, _event, state) do
    tasks = Enum.reject(state.tasks, &(&1.id == id))
    persist_tasks(state.store, tasks)
    %{state | tasks: tasks}
  end

  def handle_event(:task_list_scrolled, %{data: %{scroll_y: sy}}, state) when is_number(sy) do
    %{state | task_scroll_y: sy * 1.0}
  end

  def handle_event(:note_search_changed, %{data: %{text: query}}, state) when is_binary(query) do
    %{state | note_search: query, note_scroll_y: 0.0}
  end

  def handle_event({:select_note, id}, _event, state) do
    %{state | selected_note_id: id}
  end

  def handle_event(:new_note, _event, state) do
    id = state.next_note_id
    note = %{id: id, title: "New Note ##{id}", body: ""}
    notes = [note | state.notes]
    persist_notes(state.store, notes)
    %{state | notes: notes, next_note_id: id + 1, selected_note_id: id, note_scroll_y: 0.0}
  end

  def handle_event(:note_title_changed, %{data: %{text: new_title}}, state)
      when is_binary(new_title) do
    update_selected_note(state, fn note -> %{note | title: new_title} end)
  end

  def handle_event(:note_body_changed, %{data: %{text: new_body}}, state)
      when is_binary(new_body) do
    update_selected_note(state, fn note -> %{note | body: new_body} end)
  end

  def handle_event({:delete_note, id}, _event, state) do
    notes = Enum.reject(state.notes, &(&1.id == id))

    next_selected =
      cond do
        state.selected_note_id != id -> state.selected_note_id
        notes != [] -> hd(notes).id
        true -> nil
      end

    persist_notes(state.store, notes)
    %{state | notes: notes, selected_note_id: next_selected}
  end

  def handle_event(:note_list_scrolled, %{data: %{scroll_y: sy}}, state) when is_number(sy) do
    %{state | note_scroll_y: sy * 1.0}
  end

  def handle_event(:run_gc, _event, state) do
    before_bytes = :erlang.memory(:total)
    Enum.each(Process.list(), &:erlang.garbage_collect/1)
    after_bytes = :erlang.memory(:total)
    reclaimed = max(0, before_bytes - after_bytes)

    next_seq = state.beam.sample_seq + 1

    %{
      state
      | beam: sample_beam(next_seq),
        gc_count: state.gc_count + 1,
        last_gc_reclaimed: reclaimed
    }
  end

  def handle_event(_tag, _event, state), do: state

  @impl true
  def handle_info(:tick, state) do
    if state.auto_refresh do
      Process.send_after(self(), :tick, 1_000)
    end

    next_seq = state.beam.sample_seq + 1
    %{state | beam: sample_beam(next_seq)}
  end

  def handle_info(_msg, state), do: state

  # --- State & Persistence Helpers ---

  defp add_task_from_draft(state) do
    title = String.trim(state.task_draft)

    if title == "" do
      state
    else
      id = state.next_task_id
      task = %{id: id, title: title, done: false}
      tasks = [task | state.tasks]
      persist_tasks(state.store, tasks)
      %{state | tasks: tasks, next_task_id: id + 1, task_draft: "", task_scroll_y: 0.0}
    end
  end

  defp update_selected_note(%{selected_note_id: nil} = state, _fun), do: state

  defp update_selected_note(state, fun) do
    notes =
      Enum.map(state.notes, fn note ->
        if note.id == state.selected_note_id, do: fun.(note), else: note
      end)

    persist_notes(state.store, notes)
    %{state | notes: notes}
  end

  defp filter_tasks(tasks, :all), do: tasks
  defp filter_tasks(tasks, :active), do: Enum.filter(tasks, &(not &1.done))
  defp filter_tasks(tasks, :done), do: Enum.filter(tasks, & &1.done)

  defp filter_notes(notes, ""), do: notes

  defp filter_notes(notes, query) do
    needle = String.downcase(String.trim(query))

    if needle == "" do
      notes
    else
      Enum.filter(notes, fn note ->
        String.contains?(String.downcase(note.title), needle) or
          String.contains?(String.downcase(note.body), needle)
      end)
    end
  end

  defp start_store(path) do
    case Store.start_link(path: path) do
      {:ok, pid} ->
        pid

      {:error, _reason} ->
        {:ok, mem_pid} = Store.start_link([])
        mem_pid
    end
  end

  defp load_or_seed_tasks(store) do
    tasks =
      case Store.get(store, @tasks_key, :missing) do
        list when is_list(list) ->
          list

        _ ->
          seeded = [
            %{id: 1, title: "Review BEAM memory & scheduler telemetry", done: true},
            %{id: 2, title: "Capture release checklist in Notes", done: false},
            %{id: 3, title: "Run mix test && mix format --check-formatted", done: false}
          ]

          persist_tasks(store, seeded)
          seeded
      end

    next_id = tasks |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end) |> Kernel.+(1)
    {tasks, next_id}
  end

  defp load_or_seed_notes(store) do
    notes =
      case Store.get(store, @notes_key, :missing) do
        list when is_list(list) ->
          list

        _ ->
          seeded = [
            %{
              id: 1,
              title: "Vitro Studio Architecture",
              body: "100% pure Elixir desktop UI backed by Vitro.Store DETS persistence."
            },
            %{
              id: 2,
              title: "BEAM Inspection Tips",
              body: "Use Run Garbage Collect to reclaim unreferenced heap & binary memory."
            }
          ]

          persist_notes(store, seeded)
          seeded
      end

    next_id = notes |> Enum.map(& &1.id) |> Enum.max(fn -> 0 end) |> Kernel.+(1)
    {notes, next_id}
  end

  defp persist_tasks(nil, _tasks), do: :ok

  defp persist_tasks(store, tasks) do
    Store.put(store, @tasks_key, tasks)
    Store.sync(store)
  catch
    :exit, _ -> :ok
  end

  defp persist_notes(nil, _notes), do: :ok

  defp persist_notes(store, notes) do
    Store.put(store, @notes_key, notes)
    Store.sync(store)
  catch
    :exit, _ -> :ok
  end

  # --- BEAM Introspection & Formatting ---

  defp sample_beam(seq) do
    mem = :erlang.memory()
    {wall_ms, _} = :erlang.statistics(:wall_clock)

    %{
      sample_seq: seq,
      otp_release: to_string(:erlang.system_info(:otp_release)),
      schedulers: :erlang.system_info(:schedulers_online),
      process_count: :erlang.system_info(:process_count),
      process_limit: :erlang.system_info(:process_limit),
      atom_count: :erlang.system_info(:atom_count),
      atom_limit: :erlang.system_info(:atom_limit),
      ets_count: length(:ets.all()),
      uptime_seconds: div(wall_ms, 1_000),
      memory_total: Keyword.get(mem, :total, 0),
      memory_processes: Keyword.get(mem, :processes, 0),
      memory_binary: Keyword.get(mem, :binary, 0),
      memory_ets: Keyword.get(mem, :ets, 0),
      memory_code: Keyword.get(mem, :code, 0),
      memory_system: Keyword.get(mem, :system, 0)
    }
  end

  defp format_mb(bytes) when is_integer(bytes) do
    :erlang.float_to_binary(bytes / 1_048_576, decimals: 2)
  end

  defp format_kb(bytes) when is_integer(bytes) do
    :erlang.float_to_binary(bytes / 1_024, decimals: 1) <> " KB"
  end

  defp format_uptime(total_seconds) when is_integer(total_seconds) and total_seconds >= 0 do
    hours = div(total_seconds, 3_600)
    minutes = total_seconds |> rem(3_600) |> div(60)
    seconds = rem(total_seconds, 60)

    [hours, minutes, seconds]
    |> Enum.map_join(":", fn n ->
      n |> Integer.to_string() |> String.pad_leading(2, "0")
    end)
  end

  defp clamp(val, min_val, _max_val) when val < min_val, do: min_val
  defp clamp(val, _min_val, max_val) when val > max_val, do: max_val
  defp clamp(val, _min_val, _max_val), do: val
end
