defmodule TaskStudioApp do
  @moduledoc """
  Local-first desktop task & notes studio showcasing Vitro's desktop UX features.

  Demonstrates:
    * Persistent local tasks & multi-line notes backed by `Vitro.Store` (ETS + optional DETS)
    * `Vitro.Widgets.text_area/1` for multi-line task notes
    * `Vitro.Form` validation for creating new tasks
    * Native `tooltip` hints, right-click `context_menu` + `:on_context_menu`,
      and `accept_file_drop: true` + `:on_file_drop` file attachments
    * `Vitro.Desktop.Notifications` feedback and live `app_name` / `app_icon` branding

  Run on desktop:

      mix vitro.run examples/task_studio.exs --width 1100 --height 720
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Desktop.Notifications
  alias Vitro.Form
  alias Vitro.Store
  alias Vitro.Theme
  alias Vitro.Widgets

  @tasks_key :task_studio_tasks
  @compact_breakpoint 720.0
  @emerald {:rgba, 16, 185, 129, 255}
  @emerald_soft {:rgba, 16, 185, 129, 34}
  @context_menu_items ["Toggle Done", "Duplicate", "Delete"]

  ## Vitro.App Callbacks

  @impl true
  def init(opts \\ []) do
    viewport = normalize_viewport(Keyword.get(opts, :viewport, {1100.0, 720.0}))

    app_name =
      case Keyword.get(opts, :app_name) do
        name when is_binary(name) and name != "" -> name
        _ -> "Task Studio"
      end

    app_icon =
      case Keyword.get(opts, :app_icon) do
        icon when is_binary(icon) and icon != "" -> icon
        _ -> "sf:checklist:#10B981"
      end

    {store, store_path} = init_store(opts)
    tasks = load_or_seed_tasks(store)
    next_id = next_task_id(tasks)

    selected_id =
      case tasks do
        [first | _] -> first.id
        [] -> nil
      end

    form = new_task_form()

    notification_backend =
      case Keyword.fetch(opts, :notification_backend) do
        {:ok, backend} -> backend
        :error -> Notifications.platform()
      end

    %{
      viewport: viewport,
      app_name: app_name,
      app_icon: app_icon,
      theme_mode: Keyword.get(opts, :theme_mode, :dark),
      store: store,
      store_path: store_path,
      tasks: tasks,
      next_id: next_id,
      selected_id: selected_id,
      filter: :all,
      form: form,
      form_error_visible?: false,
      notification_backend: notification_backend,
      last_notice: "Ready • #{length(tasks)} local tasks loaded from Vitro.Store"
    }
  end

  @impl true
  def render(state) do
    theme = build_theme(state.theme_mode)
    {vw, _vh} = state.viewport
    compact? = vw < @compact_breakpoint

    workspace =
      if compact? do
        scroll_view(
          [
            key: :compact_scroll,
            direction: :column,
            flex_grow: 1.0,
            padding: 14.0,
            gap: 12.0,
            show_scrollbars: true
          ],
          [
            render_task_list_panel(state, theme, true),
            Widgets.divider(key: :compact_divider, orientation: :horizontal, theme: theme),
            render_detail_panel(state, theme, true)
          ]
        )
      else
        row(
          [
            key: :desktop_workspace,
            flex_grow: 1.0,
            align: :stretch
          ],
          [
            render_task_list_panel(state, theme, false),
            Widgets.divider(key: :desktop_divider, orientation: :vertical, theme: theme),
            render_detail_panel(state, theme, false)
          ]
        )
      end

    window(
      [
        key: :task_studio_window,
        title: "#{state.app_name} — Local-First Tasks & Notes",
        app_name: state.app_name,
        app_icon: state.app_icon,
        width: vw,
        height: elem(state.viewport, 1),
        min_width: 380.0,
        min_height: 520.0,
        direction: :column,
        align: :stretch,
        background_color: Theme.color(theme, :background),
        on_resize: :window_resize
      ],
      [
        render_header(state, theme, compact?),
        Widgets.divider(key: :header_divider, orientation: :horizontal, theme: theme),
        render_create_bar(state, theme, compact?),
        Widgets.divider(key: :create_divider, orientation: :horizontal, theme: theme),
        workspace,
        Widgets.divider(key: :footer_divider, orientation: :horizontal, theme: theme),
        render_footer(state, theme)
      ]
    )
  end

  @impl true
  def handle_event(:window_resize, %{data: %{width: w, height: h}}, state) do
    %{state | viewport: {w * 1.0, h * 1.0}}
  end

  def handle_event(:toggle_theme, _event, state) do
    next_mode = if state.theme_mode == :dark, do: :light, else: :dark
    %{state | theme_mode: next_mode, last_notice: "Switched to #{next_mode} theme"}
  end

  def handle_event({:set_filter, filter}, _event, state)
      when filter in [:all, :active, :done] do
    %{state | filter: filter}
  end

  def handle_event(:new_task_title_changed, %{data: %{text: text}}, state) do
    next_form = Form.set_field(state.form, :title, text)
    %{state | form: next_form}
  end

  def handle_event({:set_new_priority, priority}, _event, state)
      when priority in [:low, :medium, :high] do
    next_form = Form.set_field(state.form, :priority, priority)
    %{state | form: next_form}
  end

  def handle_event(:create_task, _event, state) do
    validated = Form.validate(state.form)

    if Form.valid?(validated) do
      vals = Form.values(validated)
      title = String.trim(vals.title)
      priority = Map.get(vals, :priority, :medium)

      new_task = %{
        id: state.next_id,
        title: title,
        notes: "",
        done: false,
        priority: priority,
        attachments: []
      }

      tasks = [new_task | state.tasks]
      persist_tasks(state.store, tasks)
      notify_user(state, "Task Created", "\"#{title}\" saved to Vitro.Store")

      %{
        state
        | tasks: tasks,
          next_id: state.next_id + 1,
          selected_id: new_task.id,
          form: new_task_form(),
          form_error_visible?: false,
          last_notice: "Created task ##{new_task.id}: #{title}"
      }
    else
      err = Form.field_error(validated, :title) || "invalid task title"

      %{
        state
        | form: validated,
          form_error_visible?: true,
          last_notice: "Validation error: title #{err}"
      }
    end
  end

  def handle_event({:select_task, id}, _event, state) do
    %{state | selected_id: id}
  end

  def handle_event({:update_notes, id}, %{data: %{text: text}}, state) do
    tasks =
      update_task_by_id(state.tasks, id, fn task ->
        %{task | notes: text}
      end)

    persist_tasks(state.store, tasks)
    %{state | tasks: tasks, last_notice: "Saved notes for task ##{id}"}
  end

  def handle_event({:toggle_done, id}, _event, state) do
    toggle_task_done(state, id)
  end

  def handle_event({:duplicate_task, id}, _event, state) do
    duplicate_task(state, id)
  end

  def handle_event({:delete_task, id}, _event, state) do
    delete_task(state, id)
  end

  def handle_event({:task_context_menu, id}, %{data: %{item: item}}, state) do
    case item do
      "Toggle Done" -> toggle_task_done(state, id)
      "Duplicate" -> duplicate_task(state, id)
      "Delete" -> delete_task(state, id)
      _ -> state
    end
  end

  def handle_event({:task_file_drop, id}, %{data: %{paths: paths}}, state)
      when is_list(paths) do
    attach_files_to_task(state, id, paths)
  end

  def handle_event({:remove_attachment, id, path}, _event, state) do
    tasks =
      update_task_by_id(state.tasks, id, fn task ->
        %{task | attachments: Enum.reject(task.attachments, &(&1 == path))}
      end)

    persist_tasks(state.store, tasks)
    %{state | tasks: tasks, last_notice: "Removed #{Path.basename(path)}"}
  end

  def handle_event(:send_test_notification, _event, state) do
    active_count = Enum.count(state.tasks, &(not &1.done))
    done_count = Enum.count(state.tasks, & &1.done)

    notify_user(
      state,
      state.app_name,
      "#{active_count} active tasks • #{done_count} completed"
    )

    %{
      state
      | last_notice: "Notification sent (#{active_count} active, #{done_count} done)"
    }
  end

  def handle_event(_tag, _event, state), do: state

  ## Rendering Helpers

  defp render_header(state, theme, compact?) do
    done_count = Enum.count(state.tasks, & &1.done)
    total_count = length(state.tasks)

    row(
      [
        key: :studio_header,
        padding: {10.0, 16.0},
        align: :center,
        justify: :space_between,
        gap: 12.0,
        background_color: Theme.color(theme, :surface),
        flex_shrink: 0.0
      ],
      [
        row([key: :header_brand, align: :center, gap: 10.0, flex_shrink: 0.0], [
          box(
            [
              key: :brand_icon_box,
              width: 30.0,
              height: 30.0,
              border_radius: 8.0,
              align: :center,
              justify: :center,
              background_color: @emerald_soft
            ],
            [
              image(
                key: :brand_symbol,
                symbol: "checklist",
                symbol_color: @emerald,
                width: 18.0,
                height: 18.0
              )
            ]
          ),
          column([key: :brand_titles, gap: 1.0], [
            text(state.app_name,
              key: :brand_title,
              font_size: Theme.font_size(theme, :lg),
              font_weight: :bold,
              color: Theme.color(theme, :text)
            ),
            if(!compact?,
              do:
                text("Local-First Tasks, Notes & File Drop",
                  key: :brand_subtitle,
                  font_size: Theme.font_size(theme, :xs),
                  color: Theme.color(theme, :text_muted)
                )
            )
          ]),
          Widgets.badge("#{done_count}/#{total_count} Done",
            key: :progress_badge,
            variant: :success,
            theme: theme
          )
        ]),
        row([key: :header_actions, align: :center, gap: 8.0, flex_shrink: 0.0], [
          Widgets.button("Notify",
            key: :notify_btn,
            variant: :secondary,
            tooltip: "Send a native desktop notification",
            on_click: :send_test_notification,
            theme: theme
          ),
          Widgets.button(if(state.theme_mode == :dark, do: "Light", else: "Dark"),
            key: :theme_toggle_btn,
            variant: :ghost,
            tooltip: "Toggle Light / Dark theme",
            on_click: :toggle_theme,
            theme: theme
          )
        ])
      ]
    )
  end

  defp render_create_bar(state, theme, compact?) do
    form_vals = Form.values(state.form)
    title_val = Map.get(form_vals, :title, "")
    priority_val = Map.get(form_vals, :priority, :medium)
    title_err = if state.form_error_visible?, do: Form.field_error(state.form, :title), else: nil

    input_row =
      row(
        [
          key: :create_inputs_row,
          align: :center,
          gap: 8.0,
          flex_shrink: 0.0
        ],
        [
          text_input(
            key: :new_task_title_input,
            value: title_val,
            placeholder: "New task title (2-80 chars)...",
            flex_grow: 1.0,
            height: 36.0,
            padding: {6.0, 10.0},
            font_size: Theme.font_size(theme, :md),
            color: Theme.color(theme, :text),
            placeholder_color: Theme.color(theme, :text_muted),
            background_color: Theme.color(theme, :surface),
            border_color:
              if(title_err,
                do: Theme.color(theme, :danger),
                else: Theme.color(theme, :border)
              ),
            border_width: 1.0,
            border_radius: Theme.radius(theme, :md),
            focus_ring_color: Theme.color(theme, :focus_ring),
            on_change: :new_task_title_changed
          ),
          if(!compact?,
            do: render_priority_picker(priority_val, theme)
          ),
          Widgets.button("Add Task",
            key: :create_task_btn,
            variant: :primary,
            tooltip: "Validate with Vitro.Form and save task",
            on_click: :create_task,
            theme: theme
          )
        ]
      )

    error_nodes =
      if is_binary(title_err) do
        [
          text("Task title #{title_err}",
            key: :create_task_error,
            font_size: Theme.font_size(theme, :xs),
            color: Theme.color(theme, :danger)
          )
        ]
      else
        []
      end

    column(
      [
        key: :create_bar,
        padding: {10.0, 16.0},
        gap: 6.0,
        background_color: Theme.color(theme, :surface_alt),
        flex_shrink: 0.0
      ],
      [input_row | error_nodes]
    )
  end

  defp render_priority_picker(selected, theme) do
    row([key: :priority_picker, gap: 4.0, align: :center, flex_shrink: 0.0], [
      priority_chip(:low, "Low", selected, theme),
      priority_chip(:medium, "Med", selected, theme),
      priority_chip(:high, "High", selected, theme)
    ])
  end

  defp priority_chip(priority, label, selected, theme) do
    active? = priority == selected

    Widgets.button(label,
      key: {:priority_chip, priority},
      variant: if(active?, do: :primary, else: :secondary),
      padding: {6.0, 10.0},
      tooltip: "Set priority to #{label}",
      on_click: {:set_new_priority, priority},
      theme: theme
    )
  end

  defp render_task_list_panel(state, theme, compact?) do
    visible_tasks = filter_tasks(state.tasks, state.filter)

    task_nodes =
      if visible_tasks == [] do
        [
          Widgets.card([key: :empty_tasks_card, theme: theme], [
            text("No tasks match this filter.",
              key: :empty_tasks_label,
              font_size: Theme.font_size(theme, :md),
              color: Theme.color(theme, :text_muted)
            )
          ])
        ]
      else
        Enum.map(visible_tasks, fn task ->
          render_task_row(task, task.id == state.selected_id, theme)
        end)
      end

    list_container =
      if compact? do
        column([key: :compact_task_list, gap: 8.0], task_nodes)
      else
        scroll_view(
          [
            key: :task_list_scroll,
            direction: :column,
            flex_grow: 1.0,
            gap: 8.0,
            padding: 2.0,
            show_scrollbars: true
          ],
          task_nodes
        )
      end

    panel_opts =
      if compact? do
        [key: :task_list_panel, gap: 10.0, flex_shrink: 0.0]
      else
        [
          key: :task_list_panel,
          width: 360.0,
          padding: 14.0,
          gap: 10.0,
          flex_shrink: 0.0,
          background_color: Theme.color(theme, :background)
        ]
      end

    column(panel_opts, [
      row([key: :filter_header, align: :center, justify: :space_between, flex_shrink: 0.0], [
        Widgets.tabs(
          [{:all, "All"}, {:active, "Active"}, {:done, "Done"}],
          state.filter,
          key: :filter_tabs,
          on_select: :set_filter,
          theme: theme
        ),
        text("#{length(visible_tasks)} shown",
          key: :visible_count_text,
          font_size: Theme.font_size(theme, :xs),
          color: Theme.color(theme, :text_muted)
        )
      ]),
      list_container
    ])
  end

  defp render_task_row(task, selected?, theme) do
    border_color =
      if selected?, do: Theme.color(theme, :primary), else: Theme.color(theme, :border)

    bg_color =
      if selected?, do: Theme.color(theme, :surface_alt), else: Theme.color(theme, :surface)

    attachment_badge =
      if task.attachments != [] do
        [
          Widgets.badge("#{length(task.attachments)} file(s)",
            key: {:task_files_badge, task.id},
            variant: :secondary,
            theme: theme
          )
        ]
      else
        []
      end

    Widgets.card(
      [
        key: {:task_card, task.id},
        padding: 12.0,
        gap: 6.0,
        border_color: border_color,
        border_width: if(selected?, do: 1.5, else: 1.0),
        background_color: bg_color,
        tooltip: "Click to edit • Right-click for menu • Drop files to attach",
        context_menu: @context_menu_items,
        on_context_menu: {:task_context_menu, task.id},
        accept_file_drop: true,
        on_file_drop: {:task_file_drop, task.id},
        on_click: {:select_task, task.id},
        theme: theme
      ],
      [
        row([key: {:task_row_top, task.id}, align: :center, justify: :space_between, gap: 8.0], [
          row([key: {:task_row_left, task.id}, align: :center, gap: 8.0, flex_grow: 1.0], [
            Widgets.checkbox(task.done,
              key: {:task_check, task.id},
              on_change: {:toggle_done, task.id},
              theme: theme
            ),
            text(task.title,
              key: {:task_title, task.id},
              font_size: Theme.font_size(theme, :md),
              font_weight: if(selected?, do: :bold, else: :semibold),
              color:
                if(task.done,
                  do: Theme.color(theme, :text_muted),
                  else: Theme.color(theme, :text)
                ),
              max_lines: 1,
              text_overflow: :ellipsis
            )
          ]),
          priority_badge(task.priority, task.id, theme)
        ]),
        row([key: {:task_row_meta, task.id}, align: :center, gap: 8.0], [
          text(notes_preview(task.notes),
            key: {:task_preview, task.id},
            font_size: Theme.font_size(theme, :xs),
            color: Theme.color(theme, :text_muted),
            flex_grow: 1.0,
            max_lines: 1,
            text_overflow: :ellipsis
          )
          | attachment_badge
        ])
      ]
    )
  end

  defp render_detail_panel(state, theme, compact?) do
    selected_task = Enum.find(state.tasks, &(&1.id == state.selected_id))

    panel_opts =
      if compact? do
        [key: :detail_panel, gap: 12.0, flex_shrink: 0.0]
      else
        [
          key: :detail_panel,
          flex_grow: 1.0,
          padding: 16.0,
          gap: 12.0,
          background_color: Theme.color(theme, :background)
        ]
      end

    case selected_task do
      nil ->
        column(panel_opts, [
          Widgets.card([key: :no_selection_card, theme: theme], [
            text("Select or create a task to edit notes and drop file attachments.",
              key: :no_selection_text,
              font_size: Theme.font_size(theme, :md),
              color: Theme.color(theme, :text_muted)
            )
          ])
        ])

      task ->
        column(panel_opts, [
          render_detail_header(task, theme),
          column([key: :notes_section, gap: 6.0, flex_grow: 1.0], [
            text("Multi-line Notes (auto-saved to Vitro.Store)",
              key: :notes_label,
              font_size: Theme.font_size(theme, :sm),
              font_weight: :semibold,
              color: Theme.color(theme, :text_muted)
            ),
            Widgets.text_area(
              key: :task_notes_area,
              value: task.notes,
              placeholder: "Write multi-line specs, acceptance criteria, or scratch notes...",
              rows: 7,
              flex_grow: if(compact?, do: 0.0, else: 1.0),
              on_change: {:update_notes, task.id},
              theme: theme
            )
          ]),
          render_dropzone(task, theme)
        ])
    end
  end

  defp render_detail_header(task, theme) do
    Widgets.card([key: :detail_header_card, padding: 14.0, gap: 10.0, theme: theme], [
      row([key: :detail_title_row, align: :center, justify: :space_between, gap: 10.0], [
        column([key: :detail_title_col, gap: 4.0, flex_grow: 1.0], [
          text(task.title,
            key: :detail_task_title,
            font_size: Theme.font_size(theme, :xl),
            font_weight: :bold,
            color: Theme.color(theme, :text)
          ),
          row([key: :detail_badges, align: :center, gap: 6.0], [
            Widgets.badge(if(task.done, do: "Completed", else: "Active"),
              key: :detail_status_badge,
              variant: if(task.done, do: :success, else: :primary),
              theme: theme
            ),
            priority_badge(task.priority, {:detail, task.id}, theme),
            text("Task ##{task.id}",
              key: :detail_id_text,
              font_size: Theme.font_size(theme, :xs),
              color: Theme.color(theme, :text_muted)
            )
          ])
        ]),
        row([key: :detail_actions, align: :center, gap: 6.0, flex_shrink: 0.0], [
          Widgets.button(if(task.done, do: "Reopen", else: "Complete"),
            key: :detail_toggle_btn,
            variant: :secondary,
            tooltip: "Toggle task completion state",
            on_click: {:toggle_done, task.id},
            theme: theme
          ),
          Widgets.button("Duplicate",
            key: :detail_dup_btn,
            variant: :secondary,
            tooltip: "Duplicate task with notes and attachments",
            on_click: {:duplicate_task, task.id},
            theme: theme
          ),
          Widgets.button("Delete",
            key: :detail_del_btn,
            variant: :danger,
            tooltip: "Delete task from Vitro.Store",
            on_click: {:delete_task, task.id},
            theme: theme
          )
        ])
      ])
    ])
  end

  defp render_dropzone(task, theme) do
    attachment_rows =
      if task.attachments == [] do
        [
          text("Drag & drop files from Finder here to attach them to this task.",
            key: :dropzone_hint,
            font_size: Theme.font_size(theme, :sm),
            color: Theme.color(theme, :text_muted)
          )
        ]
      else
        Enum.with_index(task.attachments)
        |> Enum.map(fn {path, idx} ->
          row(
            [
              key: {:attachment_row, task.id, idx},
              align: :center,
              justify: :space_between,
              gap: 8.0,
              padding: {4.0, 8.0},
              border_radius: Theme.radius(theme, :sm),
              background_color: Theme.color(theme, :surface_alt)
            ],
            [
              column([key: {:attachment_info, task.id, idx}, gap: 1.0, flex_grow: 1.0], [
                text(Path.basename(path),
                  key: {:attachment_name, task.id, idx},
                  font_size: Theme.font_size(theme, :sm),
                  font_weight: :semibold,
                  color: Theme.color(theme, :text)
                ),
                text(path,
                  key: {:attachment_path, task.id, idx},
                  font_size: Theme.font_size(theme, :xs),
                  color: Theme.color(theme, :text_muted),
                  max_lines: 1,
                  text_overflow: :ellipsis
                )
              ]),
              Widgets.button("Remove",
                key: {:remove_attachment_btn, task.id, idx},
                variant: :ghost,
                padding: {2.0, 8.0},
                tooltip: "Detach file from task",
                on_click: {:remove_attachment, task.id, path},
                theme: theme
              )
            ]
          )
        end)
      end

    Widgets.card(
      [
        key: :task_dropzone,
        padding: 12.0,
        gap: 8.0,
        border_color: @emerald,
        border_width: 1.5,
        accept_file_drop: true,
        on_file_drop: {:task_file_drop, task.id},
        tooltip: "Drop files onto this zone to attach them",
        theme: theme
      ],
      [
        row([key: :dropzone_header, align: :center, justify: :space_between], [
          text("Attachments (#{length(task.attachments)})",
            key: :dropzone_title,
            font_size: Theme.font_size(theme, :sm),
            font_weight: :semibold,
            color: Theme.color(theme, :text)
          ),
          Widgets.badge("FILE DROP READY",
            key: :dropzone_badge,
            variant: :success,
            theme: theme
          )
        ])
        | attachment_rows
      ]
    )
  end

  defp render_footer(state, theme) do
    row(
      [
        key: :studio_footer,
        padding: {6.0, 16.0},
        align: :center,
        justify: :space_between,
        background_color: Theme.color(theme, :surface),
        flex_shrink: 0.0
      ],
      [
        text(state.last_notice,
          key: :footer_notice,
          font_size: Theme.font_size(theme, :xs),
          color: Theme.color(theme, :text_muted),
          max_lines: 1,
          text_overflow: :ellipsis
        ),
        text("Store: #{format_store_label(state.store_path)}",
          key: :footer_store,
          font_size: Theme.font_size(theme, :xs),
          color: Theme.color(theme, :text_muted)
        )
      ]
    )
  end

  ## State & Persistence Helpers

  defp new_task_form do
    Form.new(
      %{title: "", priority: :medium},
      %{title: [:required, {:min_length, 2}, {:max_length, 80}]}
    )
  end

  defp init_store(opts) do
    case Keyword.get(opts, :store) do
      store when is_pid(store) or (is_atom(store) and not is_nil(store)) ->
        {store, Keyword.get(opts, :store_path)}

      _ ->
        store_path =
          case Keyword.fetch(opts, :store_path) do
            {:ok, path} -> path
            :error -> Path.join(System.user_home!(), ".vitro_task_studio.dets")
          end

        {start_store(store_path), store_path}
    end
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
        {:ok, pid} = Store.start_link([])
        pid
    end
  end

  defp load_or_seed_tasks(store) do
    case Store.get(store, @tasks_key, :missing) do
      tasks when is_list(tasks) and tasks != [] ->
        tasks

      _ ->
        seeded = default_tasks()
        persist_tasks(store, seeded)
        seeded
    end
  end

  defp default_tasks do
    [
      %{
        id: 1,
        title: "Review Desktop UX Release Notes",
        notes:
          "- Verify multi-line Widgets.text_area editing\n- Test right-click context menu actions\n- Confirm Finder file drag-and-drop",
        done: false,
        priority: :high,
        attachments: []
      },
      %{
        id: 2,
        title: "Wire Native Notifications Feedback",
        notes:
          "Vitro.Desktop.Notifications dispatches through Cocoa on macOS, notify-send on Linux, and PowerShell on Windows.",
        done: true,
        priority: :medium,
        attachments: []
      },
      %{
        id: 3,
        title: "Prepare v0.2.0 Hex Package",
        notes: "Double-check SHA256SUMS.txt checksum verification and 5-arch release builds.",
        done: false,
        priority: :low,
        attachments: []
      }
    ]
  end

  defp next_task_id([]), do: 1

  defp next_task_id(tasks) do
    (tasks |> Enum.map(& &1.id) |> Enum.max()) + 1
  end

  defp persist_tasks(nil, _tasks), do: :ok

  defp persist_tasks(store, tasks) do
    Store.put(store, @tasks_key, tasks)
    Store.sync(store)
  catch
    :exit, _ -> :ok
  end

  defp toggle_task_done(state, id) do
    case Enum.find(state.tasks, &(&1.id == id)) do
      nil ->
        state

      target ->
        next_done = not target.done
        tasks = update_task_by_id(state.tasks, id, &%{&1 | done: next_done})
        persist_tasks(state.store, tasks)
        status_word = if next_done, do: "completed", else: "reopened"
        notify_user(state, "Task #{String.capitalize(status_word)}", "\"#{target.title}\"")
        %{state | tasks: tasks, last_notice: "Task ##{id} #{status_word}"}
    end
  end

  defp duplicate_task(state, id) do
    case Enum.find(state.tasks, &(&1.id == id)) do
      nil ->
        state

      target ->
        dup = %{
          target
          | id: state.next_id,
            title: "#{target.title} (Copy)",
            done: false
        }

        tasks = [dup | state.tasks]
        persist_tasks(state.store, tasks)
        notify_user(state, "Task Duplicated", "\"#{dup.title}\"")

        %{
          state
          | tasks: tasks,
            next_id: state.next_id + 1,
            selected_id: dup.id,
            last_notice: "Duplicated task ##{id} as ##{dup.id}"
        }
    end
  end

  defp delete_task(state, id) do
    case Enum.find(state.tasks, &(&1.id == id)) do
      nil ->
        state

      target ->
        tasks = Enum.reject(state.tasks, &(&1.id == id))
        persist_tasks(state.store, tasks)

        next_selected =
          if state.selected_id == id do
            case tasks do
              [first | _] -> first.id
              [] -> nil
            end
          else
            state.selected_id
          end

        notify_user(state, "Task Deleted", "\"#{target.title}\"")

        %{
          state
          | tasks: tasks,
            selected_id: next_selected,
            last_notice: "Deleted task ##{id}"
        }
    end
  end

  defp attach_files_to_task(state, id, paths) do
    clean_paths =
      paths
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == ""))

    if clean_paths == [] do
      state
    else
      tasks =
        update_task_by_id(state.tasks, id, fn task ->
          merged = Enum.uniq(task.attachments ++ clean_paths)
          %{task | attachments: merged}
        end)

      persist_tasks(state.store, tasks)
      notify_user(state, "Files Attached", "Added #{length(clean_paths)} file(s) to task ##{id}")

      %{
        state
        | tasks: tasks,
          last_notice: "Attached #{length(clean_paths)} file(s) to task ##{id}"
      }
    end
  end

  defp update_task_by_id(tasks, id, updater) do
    Enum.map(tasks, fn
      %{id: ^id} = task -> updater.(task)
      other -> other
    end)
  end

  defp filter_tasks(tasks, :all), do: tasks
  defp filter_tasks(tasks, :active), do: Enum.filter(tasks, &(not &1.done))
  defp filter_tasks(tasks, :done), do: Enum.filter(tasks, & &1.done)

  defp notes_preview(""), do: "No notes yet — click to write multi-line notes"

  defp notes_preview(notes) do
    notes
    |> String.split("\n", trim: true)
    |> List.first("No notes yet")
  end

  defp priority_badge(:high, key_id, theme) do
    Widgets.badge("HIGH", key: {:prio_badge, key_id}, variant: :danger, theme: theme)
  end

  defp priority_badge(:medium, key_id, theme) do
    Widgets.badge("MED", key: {:prio_badge, key_id}, variant: :warning, theme: theme)
  end

  defp priority_badge(_low, key_id, theme) do
    Widgets.badge("LOW", key: {:prio_badge, key_id}, variant: :secondary, theme: theme)
  end

  defp build_theme(mode) do
    base = Theme.for_mode(mode)
    Theme.merge(base, %{colors: %{primary: @emerald, focus_ring: @emerald}})
  end

  defp normalize_viewport({w, h}) when is_number(w) and is_number(h), do: {w * 1.0, h * 1.0}
  defp normalize_viewport(_), do: {1100.0, 720.0}

  defp format_store_label(nil), do: "in-memory ETS"
  defp format_store_label(path), do: Path.basename(path)

  defp notify_user(%{notification_backend: false}, _title, _body), do: :ok
  defp notify_user(%{notification_backend: nil}, _title, _body), do: :ok

  defp notify_user(%{notification_backend: {Notifications.Memory, server}}, title, body) do
    Notifications.Memory.notify(server, title, body)
  catch
    :exit, _ -> :ok
  end

  defp notify_user(%{notification_backend: Notifications.Memory}, title, body) do
    Notifications.Memory.notify(title, body)
  catch
    :exit, _ -> :ok
  end

  defp notify_user(%{notification_backend: mod, app_name: app_name}, title, body)
       when is_atom(mod) do
    # Dispatch native OS notification processes asynchronously so subprocess
    # invocation never blocks the UI runtime frame loop.
    spawn(fn ->
      _ = mod.notify(title, body, app_name: app_name)
    end)

    :ok
  end

  defp notify_user(_state, _title, _body), do: :ok
end
