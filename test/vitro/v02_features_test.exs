defmodule Vitro.V02FeaturesTest do
  use ExUnit.Case, async: false

  alias Vitro.Desktop.Dialogs
  alias Vitro.Desktop.Notifications
  alias Vitro.Driver.Memory
  alias Vitro.Node
  alias Vitro.Precompiled
  alias Vitro.Protocol.Event
  alias Vitro.Runtime
  alias Vitro.Store
  alias Vitro.Theme
  alias Vitro.UI
  alias Vitro.Widgets

  defmodule DispatchTestApp do
    use Vitro.App

    @impl true
    def init(_opts) do
      %{
        text_changes: [],
        context_menus: [],
        file_drops: []
      }
    end

    @impl true
    def render(_state) do
      Node.window([key: :dispatch_win, title: "Dispatch Test"], [
        Node.view(
          [
            key: :drop_zone,
            context_menu: ["Inspect", "Delete"],
            on_context_menu: :card_context_menu,
            accept_file_drop: true,
            on_file_drop: :card_file_drop
          ],
          [
            Node.text("Target Card", key: :card_label)
          ]
        ),
        UI.text_area(
          key: :notes_input,
          value: "",
          on_change: :notes_changed
        )
      ])
    end

    @impl true
    def handle_event(:card_context_menu, event, state) do
      %{state | context_menus: [{event.node_id, event.data.item} | state.context_menus]}
    end

    def handle_event(:card_file_drop, event, state) do
      %{state | file_drops: [{event.node_id, event.data.paths} | state.file_drops]}
    end

    def handle_event(:notes_changed, event, state) do
      %{state | text_changes: [{event.node_id, event.data.text} | state.text_changes]}
    end

    def handle_event(_tag, _event, state), do: state
  end

  defp find_node_id_by_prop(driver, key, value) do
    driver
    |> Memory.snapshot()
    |> Map.fetch!(:nodes)
    |> Enum.find_value(fn {id, node} ->
      if Map.get(node.props, key) == value, do: id
    end)
  end

  defp find_node_id_with_ancestor_prop(driver, key, value, ancestor_key) do
    nodes = driver |> Memory.snapshot() |> Map.fetch!(:nodes)

    Enum.find_value(nodes, fn {id, node} ->
      if Map.get(node.props, key) == value and
           has_ancestor_prop?(nodes, node.parent, ancestor_key) do
        id
      end
    end)
  end

  defp has_ancestor_prop?(_nodes, nil, _key), do: false

  defp has_ancestor_prop?(nodes, node_id, key) do
    case Map.get(nodes, node_id) do
      nil ->
        false

      node ->
        if Map.has_key?(node.props, key) do
          true
        else
          has_ancestor_prop?(nodes, node.parent, key)
        end
    end
  end

  defp build_sample_tarball!(tmp_dir, triple, version) do
    filename = Precompiled.artifact_filename(version, triple)
    tarball_path = Path.join(tmp_dir, filename)
    artifacts = Precompiled.required_artifacts(triple)

    entries =
      Enum.map(artifacts, fn name ->
        {String.to_charlist(name), "binary-payload-for-#{name}"}
      end)

    :ok = :erl_tar.create(String.to_charlist(tarball_path), entries, [:compressed])
    {:ok, sha256} = Precompiled.sha256_file(tarball_path)
    {filename, tarball_path, sha256}
  end

  describe "Vitro.Precompiled SHA256SUMS.txt verification" do
    test "checksums_url/2 and parse_checksums/1 handle standard formats and overrides" do
      assert Precompiled.checksums_url("0.2.0") ==
               "https://github.com/Manuel1471/Vitro/releases/download/v0.2.0/SHA256SUMS.txt"

      assert Precompiled.checksums_url("v0.2.0", repo: "acme/vitro") ==
               "https://github.com/acme/vitro/releases/download/v0.2.0/SHA256SUMS.txt"

      assert Precompiled.checksums_url("0.2.0", base_url: "https://cdn.example.com/releases/") ==
               "https://cdn.example.com/releases/v0.2.0/SHA256SUMS.txt"

      hex_a = String.duplicate("A", 64)
      hex_b = String.duplicate("b", 64)

      manifest = """
      # release checksums
      #{hex_a}  vitro-native-v0.2.0-aarch64-apple-darwin.tar.gz

      #{hex_b} *vitro-native-v0.2.0-x86_64-unknown-linux-gnu.tar.gz\r
      not-a-valid-line
      """

      parsed = Precompiled.parse_checksums(manifest)

      assert parsed == %{
               "vitro-native-v0.2.0-aarch64-apple-darwin.tar.gz" => String.downcase(hex_a),
               "vitro-native-v0.2.0-x86_64-unknown-linux-gnu.tar.gz" => hex_b
             }
    end

    test "ensure_installed/1 with verify_checksum: true passes on valid SHA-256 and fails on mismatch or missing entry" do
      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_v02_precomp_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      triple = "aarch64-apple-darwin"
      version = "0.2.0"
      {filename, tarball_path, valid_sha} = build_sample_tarball!(tmp_dir, triple, version)
      tarball_url = Precompiled.download_url(version, triple)
      sums_url = Precompiled.checksums_url(version)

      # 1. Valid SHA256SUMS.txt auto-fetch and extraction
      priv_ok = Path.join(tmp_dir, "priv_ok")
      test_pid = self()

      ok_downloader = fn url, dest_path ->
        send(test_pid, {:downloaded, url})

        cond do
          url == sums_url ->
            File.write!(dest_path, "#{valid_sha}  #{filename}\n")
            :ok

          url == tarball_url ->
            File.cp!(tarball_path, dest_path)
            :ok

          true ->
            {:error, {:unexpected_url, url}}
        end
      end

      assert {:ok, res} =
               Precompiled.ensure_installed(
                 priv_dir: priv_ok,
                 triple: triple,
                 version: version,
                 verify_checksum: true,
                 downloader: ok_downloader
               )

      assert res.status == :installed
      assert Precompiled.installed?(priv_dir: priv_ok, triple: triple)
      assert_received {:downloaded, ^sums_url}
      assert_received {:downloaded, ^tarball_url}

      # 2. Checksum mismatch aborts before extraction
      priv_bad = Path.join(tmp_dir, "priv_bad")
      bad_sha = String.duplicate("0", 64)

      bad_downloader = fn url, dest_path ->
        cond do
          url == sums_url ->
            File.write!(dest_path, "#{bad_sha}  #{filename}\n")
            :ok

          url == tarball_url ->
            File.cp!(tarball_path, dest_path)
            :ok
        end
      end

      assert {:error, :checksum_mismatch} =
               Precompiled.ensure_installed(
                 priv_dir: priv_bad,
                 triple: triple,
                 version: version,
                 verify_checksum: true,
                 downloader: bad_downloader
               )

      refute Precompiled.installed?(priv_dir: priv_bad, triple: triple)

      # 3. Missing entry in SHA256SUMS.txt returns {:error, {:checksum_not_found, filename}}
      priv_missing = Path.join(tmp_dir, "priv_missing")

      missing_downloader = fn url, dest_path ->
        if url == sums_url do
          File.write!(dest_path, "#{valid_sha}  some-other-file.tar.gz\n")
          :ok
        else
          flunk("tarball should not be downloaded when checksum entry is missing")
        end
      end

      assert {:error, {:checksum_not_found, ^filename}} =
               Precompiled.ensure_installed(
                 priv_dir: priv_missing,
                 triple: triple,
                 version: version,
                 verify_checksum: true,
                 downloader: missing_downloader
               )

      refute Precompiled.installed?(priv_dir: priv_missing, triple: triple)
    end
  end

  describe "Vitro.UI.text_area/1, Vitro.Widgets.text_area/1, and Vitro.Node classification" do
    test "UI.text_area/1 and Widgets.text_area/1 produce multiline :text_input nodes" do
      ui_node = UI.text_area(value: "line 1\nline 2", placeholder: "Enter notes", rows: 5)
      assert ui_node.type == :text_input
      assert ui_node.visual.multiline == true
      assert ui_node.visual.value == "line 1\nline 2"
      assert ui_node.visual.placeholder == "Enter notes"
      assert ui_node.visual.rows == 5

      ui_map_node = UI.text_area(%{value: "map value", multiline: false})
      assert ui_map_node.type == :text_input
      assert ui_map_node.visual.multiline == true

      dark = Theme.dark()

      widget_node =
        Widgets.text_area(
          key: :notes,
          rows: 6,
          placeholder: "Notes...",
          on_change: :notes_changed,
          theme: dark
        )

      assert widget_node.type == :text_input
      assert widget_node.key == :notes
      assert widget_node.visual.multiline == true
      assert widget_node.visual.rows == 6
      assert widget_node.visual.placeholder == "Notes..."
      assert widget_node.visual.focus_ring_color == Theme.color(dark, :focus_ring)
      assert widget_node.visual.border_color == Theme.color(dark, :border)
      assert widget_node.layout.padding == Theme.space(dark, :sm)
      assert widget_node.layout.height >= 72.0
      assert widget_node.events.on_change == :notes_changed

      disabled_widget = Widgets.text_area(disabled: true, height: 140.0)
      assert disabled_widget.visual.opacity == 0.6
      assert disabled_widget.layout.height == 140.0
    end

    test "Vitro.Node classifies desktop UX event and visual props and normalizes context_menu" do
      node =
        Node.new(:view,
          tooltip: "Right-click or drop files",
          context_menu: ["Toggle Done", "Duplicate", "Delete"],
          accept_file_drop: true,
          multiline: true,
          rows: 4,
          on_context_menu: :ctx_action,
          on_file_drop: :drop_action
        )

      assert node.events == %{
               on_context_menu: :ctx_action,
               on_file_drop: :drop_action
             }

      assert node.visual.tooltip == "Right-click or drop files"
      assert node.visual.context_menu == "Toggle Done|Duplicate|Delete"
      assert node.visual.accept_file_drop == true
      assert node.visual.multiline == true
      assert node.visual.rows == 4

      string_menu_node = Node.new(:view, context_menu: "Open|Close")
      assert string_menu_node.visual.context_menu == "Open|Close"
    end
  end

  describe "Vitro.Runtime desktop UX event dispatch" do
    test "routes \\x1Fvitro_ctx: and \\x1Fvitro_drop: prefixes while preserving regular :text_changed" do
      {:ok, driver} = start_supervised(Memory)
      {:ok, runtime} = start_supervised({Runtime, app: DispatchTestApp, driver: driver})

      label_id = find_node_id_by_prop(driver, :content, "Target Card")
      drop_zone_id = find_node_id_by_prop(driver, :accept_file_drop, true)
      input_id = find_node_id_by_prop(driver, :multiline, true)

      assert is_integer(label_id)
      assert is_integer(drop_zone_id)
      assert is_integer(input_id)

      # Context menu event sent on child label bubbles up to drop_zone's :on_context_menu
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: label_id,
                 data: %{text: "\x1Fvitro_ctx:Inspect"}
               })

      state1 = Runtime.app_state(runtime)
      assert state1.context_menus == [{label_id, "Inspect"}]
      assert state1.text_changes == []

      # File drop event splits newline-separated paths into %{paths: [...]}
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: drop_zone_id,
                 data: %{text: "\x1Fvitro_drop:/tmp/first.txt\n/tmp/second.md\n"}
               })

      state2 = Runtime.app_state(runtime)
      assert state2.file_drops == [{drop_zone_id, ["/tmp/first.txt", "/tmp/second.md"]}]
      assert state2.text_changes == []

      # Regular :text_changed continues routing to :on_change
      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: input_id,
                 data: %{text: "Hello multi-line world"}
               })

      state3 = Runtime.app_state(runtime)
      assert state3.text_changes == [{input_id, "Hello multi-line world"}]
    end
  end

  describe "Vitro.Desktop.Notifications and Dialogs platform selection" do
    test "Notifications.Memory records notifications and platform/0 matches OS" do
      {:ok, notif_pid} = start_supervised(Notifications.Memory)

      assert :ok =
               Notifications.notify("Build Ready", "All artifacts verified",
                 backend: {Notifications.Memory, notif_pid},
                 urgency: :normal
               )

      assert :ok = Notifications.Memory.notify(notif_pid, "Second", "Body", subtitle: "Sub")

      history = Notifications.Memory.history(notif_pid)
      assert length(history) == 2
      assert Enum.at(history, 0).title == "Build Ready"
      assert Enum.at(history, 0).body == "All artifacts verified"
      assert Enum.at(history, 0).opts.urgency == :normal
      assert Enum.at(history, 1).title == "Second"
      assert Enum.at(history, 1).opts.subtitle == "Sub"

      assert :ok = Notifications.Memory.clear_history(notif_pid)
      assert Notifications.Memory.history(notif_pid) == []

      expected_notif =
        case :os.type() do
          {:unix, :darwin} -> Notifications.MacOS
          {:unix, _} -> Notifications.Linux
          {:win32, _} -> Notifications.Windows
        end

      expected_dialogs =
        case :os.type() do
          {:unix, :darwin} -> Dialogs.MacOS
          {:unix, _} -> Dialogs.Linux
          {:win32, _} -> Dialogs.Windows
        end

      assert Notifications.platform() == expected_notif
      assert Dialogs.platform() == expected_dialogs
    end
  end

  describe "examples/task_studio.exs integration" do
    test "loads cleanly, adds task via Form, edits notes, handles context menu & file drop, and persists to Vitro.Store" do
      example_path = Path.expand("../../examples/task_studio.exs", __DIR__)
      load_result = Code.require_file(example_path)
      assert is_list(load_result) or is_nil(load_result)
      assert Code.ensure_loaded?(TaskStudioApp)

      tmp_dir =
        Path.join(System.tmp_dir!(), "vitro_task_studio_#{System.unique_integer([:positive])}")

      File.mkdir_p!(tmp_dir)
      on_exit(fn -> File.rm_rf!(tmp_dir) end)

      dets_path = Path.join(tmp_dir, "tasks.dets")

      {:ok, notif_pid} = start_supervised(Notifications.Memory)
      {:ok, driver} = start_supervised(Memory)

      {:ok, runtime} =
        start_supervised({
          Runtime,
          app: TaskStudioApp,
          app_opts: [
            store_path: dets_path,
            notification_backend: {Notifications.Memory, notif_pid}
          ],
          driver: driver,
          viewport: {1100.0, 720.0}
        })

      initial_state = Runtime.app_state(runtime)
      assert length(initial_state.tasks) == 3
      assert initial_state.app_name == "Task Studio"
      assert initial_state.app_icon == "sf:checklist:#10B981"

      # Verify invalid Form submission is rejected
      add_btn_id =
        find_node_id_by_prop(driver, :tooltip, "Validate with Vitro.Form and save task")

      assert is_integer(add_btn_id)

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :pointer_down,
                 node_id: add_btn_id,
                 data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
               })

      after_invalid = Runtime.app_state(runtime)
      assert length(after_invalid.tasks) == 3
      assert after_invalid.form_error_visible? == true

      # Enter valid title and submit via Vitro.Form
      title_input_id =
        find_node_id_by_prop(driver, :placeholder, "New task title (2-80 chars)...")

      assert is_integer(title_input_id)

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: title_input_id,
                 data: %{text: "Ship v0.2.0 Release"}
               })

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :pointer_down,
                 node_id: add_btn_id,
                 data: %{x: 1.0, y: 1.0, button: 1, modifiers: 0}
               })

      after_create = Runtime.app_state(runtime)
      assert length(after_create.tasks) == 4
      created_task = Enum.find(after_create.tasks, &(&1.title == "Ship v0.2.0 Release"))
      assert created_task != nil
      assert after_create.selected_id == created_task.id

      # Edit multi-line notes in Widgets.text_area
      notes_area_id = find_node_id_by_prop(driver, :multiline, true)
      assert is_integer(notes_area_id)

      multiline_note = "Line 1: Verify checksums\nLine 2: Test macOS & Linux"

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: notes_area_id,
                 data: %{text: multiline_note}
               })

      # Trigger context menu "Toggle Done" on the new task's title in the task list (bubbles to task card)
      created_title_node_id =
        find_node_id_with_ancestor_prop(driver, :content, "Ship v0.2.0 Release", :context_menu)

      assert is_integer(created_title_node_id)

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: created_title_node_id,
                 data: %{text: "\x1Fvitro_ctx:Toggle Done"}
               })

      # Trigger file drop onto the dropzone card
      dropzone_id =
        find_node_id_by_prop(driver, :tooltip, "Drop files onto this zone to attach them")

      assert is_integer(dropzone_id)

      assert :ok =
               Memory.simulate_event(driver, %Event{
                 type: :text_changed,
                 node_id: dropzone_id,
                 data: %{text: "\x1Fvitro_drop:/tmp/SHA256SUMS.txt\n/tmp/release.md"}
               })

      final_state = Runtime.app_state(runtime)
      updated_task = Enum.find(final_state.tasks, &(&1.id == created_task.id))
      assert updated_task.notes == multiline_note
      assert updated_task.done == true
      assert updated_task.attachments == ["/tmp/SHA256SUMS.txt", "/tmp/release.md"]

      # Notifications recorded via Notifications.Memory
      assert Enum.any?(
               Notifications.Memory.history(notif_pid),
               &(&1.title == "Files Attached")
             )

      # Stop runtime (and its linked Store) then re-open DETS to verify disk persistence
      assert :ok = stop_supervised(Runtime)
      {:ok, reopened_store} = Store.start_link(path: dets_path)
      persisted_tasks = Store.get(reopened_store, :task_studio_tasks)
      GenServer.stop(reopened_store)

      persisted_task = Enum.find(persisted_tasks, &(&1.id == created_task.id))
      assert persisted_task.title == "Ship v0.2.0 Release"
      assert persisted_task.notes == multiline_note
      assert persisted_task.done == true
      assert persisted_task.attachments == ["/tmp/SHA256SUMS.txt", "/tmp/release.md"]
    end
  end

  describe "mix.exs package metadata" do
    test "defines non-empty licenses, files, links, and zero runtime deps" do
      config = Mix.Project.config()
      package = Keyword.fetch!(config, :package)

      assert config[:deps] == []
      assert is_list(package[:licenses]) and package[:licenses] != []
      assert is_list(package[:files]) and package[:files] != []
      assert "mix.exs" in package[:files]
      assert "lib" in package[:files]
      assert is_map(package[:links]) and map_size(package[:links]) > 0
    end
  end
end
