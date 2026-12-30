defmodule NotesApp do
  @moduledoc """
  Showcase Vitro Notes application combining `Vitro.UI`, `Vitro.Theme`,
  `Vitro.Widgets`, `Vitro.VirtualList`, and `Vitro.Router`.

  Run on macOS with:

      mix vitro.run examples/notes_app.exs --hot-reload
  """

  use Vitro.App

  import Vitro.UI

  alias Vitro.Router
  alias Vitro.Theme
  alias Vitro.VirtualList
  alias Vitro.Widgets

  @impl true
  def init(_opts) do
    notes =
      for idx <- 1..1_000 do
        %{
          id: idx,
          title: note_title(idx),
          body: note_body(idx),
          pinned: idx <= 3
        }
      end

    %{
      notes: notes,
      next_id: 1_001,
      selected_id: 1,
      search: "",
      scroll_y: 0.0,
      theme_mode: :light,
      router: Router.new(:workspace, %{section: :all})
    }
  end

  @impl true
  def render(state) do
    theme = Theme.for_mode(state.theme_mode)
    filtered = filter_notes(state.notes, state.search)
    selected = Enum.find(state.notes, &(&1.id == state.selected_id))

    window(
      [
        key: :notes_window,
        title: "Vitro Notes (#{length(filtered)} notes)",
        width: 920,
        height: 620,
        direction: :column,
        background_color: Theme.color(theme, :background)
      ],
      [
        render_toolbar(state, theme, length(filtered)),
        Widgets.divider(key: :toolbar_divider, theme: theme),
        render_body(state, theme, filtered, selected)
      ]
    )
  end

  defp render_toolbar(state, theme, visible_count) do
    route = Router.current(state.router)

    row(
      [
        key: :toolbar,
        padding: {Theme.space(theme, :sm), Theme.space(theme, :lg)},
        gap: Theme.space(theme, :md),
        align: :center,
        background_color: Theme.color(theme, :surface)
      ],
      [
        text("Vitro Notes",
          key: :app_title,
          font_size: Theme.font_size(theme, :lg),
          font_weight: :bold,
          color: Theme.color(theme, :text)
        ),
        Widgets.badge("#{visible_count} items",
          key: :count_badge,
          variant: :secondary,
          theme: theme
        ),
        spacer(key: :toolbar_spacer),
        Widgets.tabs(
          [{:workspace, "Notes"}, {:stats, "Stats"}],
          route.path,
          key: :nav_tabs,
          on_select: :navigate,
          theme: theme
        ),
        Widgets.switch(state.theme_mode == :dark,
          key: :theme_switch,
          label: "Dark",
          on_change: :toggle_theme,
          theme: theme
        ),
        Widgets.button("+ New Note",
          key: :new_note_btn,
          variant: :primary,
          on_click: :new_note,
          theme: theme
        )
      ]
    )
  end

  defp render_body(state, theme, filtered, selected) do
    case Router.current(state.router).path do
      :stats ->
        render_stats_view(state, theme)

      _ ->
        row(
          [
            key: :workspace_split,
            flex_grow: 1.0,
            direction: :row
          ],
          [
            render_sidebar(state, theme, filtered),
            Widgets.divider(key: :split_divider, orientation: :vertical, theme: theme),
            render_editor(theme, selected)
          ]
        )
    end
  end

  defp render_sidebar(state, theme, filtered) do
    sidebar_items = List.to_tuple(filtered)

    column(
      [
        key: :sidebar,
        width: 300.0,
        padding: Theme.space(theme, :md),
        gap: Theme.space(theme, :sm),
        background_color: Theme.color(theme, :surface_alt)
      ],
      [
        text_input(
          key: :search_input,
          value: state.search,
          placeholder: "Search #{length(state.notes)} notes...",
          height: 34.0,
          padding: Theme.space(theme, :sm),
          font_size: Theme.font_size(theme, :sm),
          color: Theme.color(theme, :text),
          placeholder_color: Theme.color(theme, :text_muted),
          background_color: Theme.color(theme, :surface),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :md),
          on_change: :search_changed
        ),
        VirtualList.render(
          sidebar_items,
          [
            key: :notes_virtual_list,
            item_height: 54.0,
            scroll_y: state.scroll_y,
            viewport_height: 490.0,
            flex_grow: 1.0,
            overscan: 4,
            on_scroll: :list_scrolled
          ],
          fn note, _idx ->
            selected? = note.id == state.selected_id

            bg =
              if selected?, do: Theme.color(theme, :primary), else: Theme.color(theme, :surface)

            fg =
              if selected?, do: Theme.color(theme, :primary_text), else: Theme.color(theme, :text)

            muted =
              if selected?,
                do: Theme.color(theme, :primary_text),
                else: Theme.color(theme, :text_muted)

            column(
              [
                key: {:note_row, note.id},
                height: 50.0,
                padding: {Theme.space(theme, :xs), Theme.space(theme, :sm)},
                margin: {0.0, 0.0, 4.0, 0.0},
                border_radius: Theme.radius(theme, :md),
                background_color: bg,
                on_click: {:select_note, note.id}
              ],
              [
                text(note.title,
                  key: {:note_title, note.id},
                  font_size: Theme.font_size(theme, :sm),
                  font_weight: :semibold,
                  color: fg,
                  max_lines: 1
                ),
                text(note.body,
                  key: {:note_preview, note.id},
                  font_size: Theme.font_size(theme, :xs),
                  color: muted,
                  max_lines: 1
                )
              ]
            )
          end
        )
      ]
    )
  end

  defp render_editor(theme, nil) do
    column(
      [
        key: :empty_editor,
        flex_grow: 1.0,
        align: :center,
        justify: :center,
        padding: Theme.space(theme, :xl)
      ],
      [
        text("Select or create a note",
          key: :empty_hint,
          font_size: Theme.font_size(theme, :lg),
          color: Theme.color(theme, :text_muted)
        )
      ]
    )
  end

  defp render_editor(theme, note) do
    word_count = note.body |> String.split(~r/\s+/, trim: true) |> length()

    column(
      [
        key: :editor_pane,
        flex_grow: 1.0,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :md)
      ],
      [
        row(
          [key: :editor_header, align: :center, gap: Theme.space(theme, :sm)],
          [
            Widgets.badge("##{note.id}", key: :note_id_badge, variant: :primary, theme: theme),
            Widgets.badge("#{word_count} words",
              key: :word_badge,
              variant: :secondary,
              theme: theme
            ),
            spacer(key: :editor_header_spacer),
            Widgets.button("Delete",
              key: :delete_note_btn,
              variant: :danger,
              on_click: {:delete_note, note.id},
              theme: theme
            )
          ]
        ),
        text_input(
          key: {:title_input, note.id},
          value: note.title,
          placeholder: "Note title...",
          height: 40.0,
          padding: Theme.space(theme, :sm),
          font_size: Theme.font_size(theme, :lg),
          color: Theme.color(theme, :text),
          placeholder_color: Theme.color(theme, :text_muted),
          background_color: Theme.color(theme, :surface),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :md),
          on_change: :title_changed
        ),
        text_input(
          key: {:body_input, note.id},
          value: note.body,
          placeholder: "Write your note...",
          multiline: true,
          flex_grow: 1.0,
          padding: Theme.space(theme, :md),
          font_size: Theme.font_size(theme, :md),
          color: Theme.color(theme, :text),
          placeholder_color: Theme.color(theme, :text_muted),
          background_color: Theme.color(theme, :surface),
          border_color: Theme.color(theme, :border),
          border_width: 1.0,
          border_radius: Theme.radius(theme, :md),
          on_change: :body_changed
        )
      ]
    )
  end

  defp render_stats_view(state, theme) do
    pinned_count = Enum.count(state.notes, & &1.pinned)

    column(
      [
        key: :stats_pane,
        flex_grow: 1.0,
        padding: Theme.space(theme, :xl),
        gap: Theme.space(theme, :lg)
      ],
      [
        Widgets.card([key: :stats_card, theme: theme], [
          text("Workspace Summary",
            key: :stats_heading,
            font_size: Theme.font_size(theme, :xl),
            font_weight: :bold,
            color: Theme.color(theme, :text)
          ),
          text("Total notes: #{length(state.notes)}",
            key: :stats_total,
            font_size: Theme.font_size(theme, :md),
            color: Theme.color(theme, :text)
          ),
          text("Pinned notes: #{pinned_count}",
            key: :stats_pinned,
            font_size: Theme.font_size(theme, :md),
            color: Theme.color(theme, :text_muted)
          ),
          Widgets.button("Back to Notes",
            key: :back_btn,
            variant: :secondary,
            on_click: :nav_back,
            theme: theme
          )
        ])
      ]
    )
  end

  @impl true
  def handle_event({:select_note, id}, _event, state) do
    %{state | selected_id: id}
  end

  def handle_event(:new_note, _event, state) do
    id = state.next_id
    note = %{id: id, title: "Untitled Note ##{id}", body: "", pinned: false}
    %{state | notes: [note | state.notes], next_id: id + 1, selected_id: id, scroll_y: 0.0}
  end

  def handle_event({:delete_note, id}, _event, state) do
    remaining = Enum.reject(state.notes, &(&1.id == id))

    next_selected =
      case remaining do
        [first | _] -> first.id
        [] -> nil
      end

    %{state | notes: remaining, selected_id: next_selected}
  end

  def handle_event(:search_changed, %{data: %{text: query}}, state) do
    %{state | search: query, scroll_y: 0.0}
  end

  def handle_event(:title_changed, %{data: %{text: new_title}}, state) do
    update_selected_note(state, fn note -> %{note | title: new_title} end)
  end

  def handle_event(:body_changed, %{data: %{text: new_body}}, state) do
    update_selected_note(state, fn note -> %{note | body: new_body} end)
  end

  def handle_event(:list_scrolled, %{data: %{scroll_y: sy}}, state) do
    %{state | scroll_y: sy}
  end

  def handle_event(:toggle_theme, _event, state) do
    next_mode = if state.theme_mode == :light, do: :dark, else: :light
    %{state | theme_mode: next_mode}
  end

  def handle_event({:navigate, path}, _event, state) do
    router =
      if path == :workspace do
        Router.new(:workspace, %{section: :all})
      else
        Router.push(state.router, path, %{})
      end

    %{state | router: router}
  end

  def handle_event(:nav_back, _event, state) do
    %{state | router: Router.pop(state.router)}
  end

  def handle_event(_tag, _event, state), do: state

  defp filter_notes(notes, ""), do: notes

  defp filter_notes(notes, query) do
    needle = String.downcase(query)

    Enum.filter(notes, fn note ->
      String.contains?(String.downcase(note.title), needle) or
        String.contains?(String.downcase(note.body), needle)
    end)
  end

  defp update_selected_note(%{selected_id: nil} = state, _fun), do: state

  defp update_selected_note(state, fun) do
    notes =
      Enum.map(state.notes, fn note ->
        if note.id == state.selected_id, do: fun.(note), else: note
      end)

    %{state | notes: notes}
  end

  defp note_title(1), do: "Vitro Architecture Notes"
  defp note_title(2), do: "Phase 3 UI & VirtualList"
  defp note_title(3), do: "Release Checklist"
  defp note_title(idx), do: "Note ##{idx}"

  defp note_body(1), do: "Zero-dep Elixir desktop UI runtime with binary protocol v1."
  defp note_body(2), do: "VirtualList mounts only visible rows + overscan in O(1)."
  defp note_body(3), do: "Verify mix format, mix test, and native macOS driver."
  defp note_body(idx), do: "Sample note body for item #{idx} rendered via VirtualList."
end
