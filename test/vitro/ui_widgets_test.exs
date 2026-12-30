defmodule Vitro.UIWidgetsTest do
  use ExUnit.Case, async: true

  import Vitro.UI

  alias Vitro.Driver.Memory
  alias Vitro.Layout
  alias Vitro.Protocol
  alias Vitro.Reconciler
  alias Vitro.Theme
  alias Vitro.Widgets

  describe "Vitro.Theme" do
    test "provides light and dark themes with valid RGBA design tokens and merge/4 helpers" do
      light = Theme.light()
      dark = Theme.dark()

      assert Theme.for_mode(:light) == light
      assert Theme.for_mode(:dark) == dark
      assert light.mode == :light
      assert dark.mode == :dark

      required_colors = [
        :background,
        :surface,
        :surface_alt,
        :border,
        :text,
        :text_muted,
        :primary,
        :primary_text,
        :danger,
        :success,
        :warning,
        :focus_ring
      ]

      for theme <- [light, dark], token <- required_colors do
        assert {:rgba, r, g, b, a} = Theme.color(theme, token)
        assert r in 0..255 and g in 0..255 and b in 0..255 and a in 0..255
      end

      assert is_float(Theme.space(light, :md))
      assert is_float(Theme.font_size(light, :md))
      assert is_float(Theme.radius(light, :md))

      # Light background is brighter than dark background, and both themes pass WCAG AA contrast
      {:rgba, lr, lg, lb, _} = Theme.color(light, :background)
      {:rgba, dr, dg, db, _} = Theme.color(dark, :background)
      assert lr + lg + lb > dr + dg + db

      assert Vitro.Accessibility.wcag_aa?(
               Theme.color(light, :text),
               Theme.color(light, :background)
             )

      assert Vitro.Accessibility.wcag_aa?(Theme.color(light, :text), Theme.color(light, :surface))

      assert Vitro.Accessibility.wcag_aa?(
               Theme.color(dark, :text),
               Theme.color(dark, :background)
             )

      assert Vitro.Accessibility.wcag_aa?(Theme.color(dark, :text), Theme.color(dark, :surface))

      assert Vitro.Accessibility.wcag_aa?(
               Theme.color(light, :primary_text),
               Theme.color(light, :primary)
             )

      custom = Theme.merge(light, %{colors: %{primary: {:rgba, 1, 2, 3, 255}}})
      assert Theme.color(custom, :primary) == {:rgba, 1, 2, 3, 255}
      assert Theme.color(custom, :background) == Theme.color(light, :background)
    end
  end

  describe "Vitro.UI DSL and all 13 Vitro.Widgets" do
    test "composes UI DSL helpers and all 13 widgets through Reconciler -> Layout -> Protocol -> Memory" do
      theme = Theme.dark()

      tree =
        window([title: "Widget Showcase", width: 900, height: 700, padding: 16], [
          column([gap: 12, flex_grow: 1.0], [
            row([gap: 8, align: :center], [
              Widgets.button("Primary",
                variant: :primary,
                on_click: :save,
                theme: theme,
                key: :b1
              ),
              Widgets.button("Danger", variant: :danger, disabled: true, theme: theme, key: :b2),
              Widgets.button("Ghost", variant: :ghost, theme: theme, key: :b3),
              spacer(),
              Widgets.badge("v0.3", variant: :success, theme: theme, key: :badge)
            ]),
            Widgets.divider(orientation: :horizontal, theme: theme),
            Widgets.card([theme: theme], [
              column([gap: 8], [
                Widgets.checkbox(true, label: "Enable sync", on_change: :sync, theme: theme),
                Widgets.switch(false, label: "Notifications", on_change: :notif, theme: theme),
                Widgets.radio(true, label: "Fast mode", on_select: :mode, theme: theme),
                Widgets.slider(0.6,
                  min: 0.0,
                  max: 1.0,
                  width: 200,
                  on_change: :slide,
                  theme: theme
                ),
                Widgets.progress(0.4, max: 1.0, width: 200, height: 8, theme: theme),
                text_input(value: "", placeholder: "Notes", height: 32)
              ])
            ]),
            Widgets.tabs([{:general, "General"}, {:advanced, "Advanced"}], :general,
              on_select: :tab,
              theme: theme
            ),
            row([gap: 12], [
              Widgets.select([{:en, "English"}, {:es, "Spanish"}], :en,
                open?: false,
                on_toggle: :tog,
                on_select: :sel,
                theme: theme
              ),
              Widgets.select([{:en, "English"}, {:es, "Spanish"}], :es,
                open?: true,
                on_toggle: :tog2,
                on_select: :sel2,
                theme: theme
              ),
              Widgets.tooltip("More info", [open?: true, theme: theme], text("Hover me")),
              Widgets.tooltip("Hidden tip", [open?: false, theme: theme], text("Target 2"))
            ]),
            stack([height: 100], [
              box(background_color: Theme.color(theme, :surface), flex_grow: 1.0),
              canvas(position: :absolute, top: 0, left: 0, width: 50, height: 50),
              image("/assets/logo.png", width: 32, height: 32)
            ]),
            scroll_view([height: 80], [text("Scrollable content")]),
            Widgets.modal(false, [title: "Closed Modal", theme: theme], [text("Hidden")]),
            Widgets.modal(true, [title: "Open Modal", on_close: :close_modal, theme: theme], [
              text("Modal body")
            ])
          ])
        ])

      {reconciler, ops, dirty_ids, _events} = Reconciler.reconcile(Reconciler.new(), tree)

      {layout, changed_frames} =
        Layout.compute(Layout.new(), reconciler.nodes, reconciler.root_id,
          viewport: {900.0, 700.0},
          dirty_ids: dirty_ids
        )

      assert map_size(layout.frames) == map_size(reconciler.nodes)

      {batch_id, _reconciler} = Reconciler.next_batch_id(reconciler)
      all_ops = ops ++ Layout.to_frame_ops(changed_frames) ++ [{:commit_batch, batch_id}]
      {:ok, iodata} = Protocol.encode_batch(all_ops)

      {:ok, driver} = start_supervised(Memory)
      assert :ok = Memory.apply_batch(driver, iodata)
      assert Memory.node_count(driver) == map_size(reconciler.nodes)
      assert Memory.node_count(driver) > 25
    end
  end
end
